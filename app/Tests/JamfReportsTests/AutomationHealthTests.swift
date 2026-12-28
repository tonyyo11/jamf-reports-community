import XCTest
@testable import JamfReports

/// Pure tests for the scheduled-run dead-man switch (2.6 trust trio #2):
/// `LaunchAgentService.lastScheduledFireDate` (past-fire resolution) and
/// `AutomationHealth.evaluate` (overdue / failing model). No launchctl, no real
/// LaunchAgents dir, no repo fixtures — all inputs are injected.
final class AutomationHealthTests: XCTestCase {

    // MARK: - Fixed clock

    /// A stable reference instant: 2026-07-06 14:30:00 local.
    private func referenceNow() -> Date {
        var comps = DateComponents()
        comps.year = 2026
        comps.month = 7
        comps.day = 6
        comps.hour = 14
        comps.minute = 30
        comps.second = 0
        return Calendar.current.date(from: comps)!
    }

    private func date(
        year: Int, month: Int, day: Int, hour: Int, minute: Int
    ) -> Date {
        var comps = DateComponents()
        comps.year = year
        comps.month = month
        comps.day = day
        comps.hour = hour
        comps.minute = minute
        comps.second = 0
        return Calendar.current.date(from: comps)!
    }

    // MARK: - lastScheduledFireDate

    func testDailyEntryResolvesTodayWhenFireAlreadyPassed() {
        let now = referenceNow()  // 14:30
        // Daily at 06:00 — today's 06:00 is the most recent past fire.
        let raw: [String: Int] = ["Hour": 6, "Minute": 0]
        let fire = LaunchAgentService.lastScheduledFireDate(from: raw, before: now)
        XCTAssertNotNil(fire)
        let expected = date(year: 2026, month: 7, day: 6, hour: 6, minute: 0)
        XCTAssertEqual(fire, expected)
    }

    func testDailyEntryResolvesYesterdayWhenFireIsLaterToday() {
        let now = referenceNow()  // 14:30
        // Daily at 22:00 — today's 22:00 hasn't happened yet, so the most recent
        // past fire is YESTERDAY at 22:00.
        let raw: [String: Int] = ["Hour": 22, "Minute": 0]
        let fire = LaunchAgentService.lastScheduledFireDate(from: raw, before: now)
        XCTAssertNotNil(fire)
        let expected = date(year: 2026, month: 7, day: 5, hour: 22, minute: 0)
        XCTAssertEqual(fire, expected)
    }

    func testFireExactlyAtNowCountsAsAlreadyFired() {
        let now = referenceNow()  // 14:30
        let raw: [String: Int] = ["Hour": 14, "Minute": 30]
        let fire = LaunchAgentService.lastScheduledFireDate(from: raw, before: now)
        // <= now, so today's 14:30 == now is the resolved past fire.
        XCTAssertEqual(fire, now)
    }

    func testWeeklyEntryResolvesMostRecentMatchingWeekday() {
        let now = referenceNow()  // 2026-07-06 is a Monday, 14:30
        // launchd Weekday 1 = Monday. 06:00 Monday already passed today.
        let raw: [String: Int] = ["Weekday": 1, "Hour": 6, "Minute": 0]
        let fire = LaunchAgentService.lastScheduledFireDate(from: raw, before: now)
        XCTAssertNotNil(fire)
        let expected = date(year: 2026, month: 7, day: 6, hour: 6, minute: 0)
        XCTAssertEqual(fire, expected)
    }

    func testWeeklyEntryResolvesPriorWeekWhenNotYetDueThisWeek() {
        let now = referenceNow()  // Monday 14:30
        // Weekday 3 = Wednesday. This week's Wednesday is in the future, so the
        // most recent past Wednesday fire is LAST week (2026-07-01).
        let raw: [String: Int] = ["Weekday": 3, "Hour": 6, "Minute": 0]
        let fire = LaunchAgentService.lastScheduledFireDate(from: raw, before: now)
        XCTAssertNotNil(fire)
        let expected = date(year: 2026, month: 7, day: 1, hour: 6, minute: 0)
        XCTAssertEqual(fire, expected)
    }

    func testArrayOfDictsPicksLatestPastFireAcrossEntries() {
        let now = referenceNow()  // 14:30
        // Two daily fires: 06:00 and 12:00. Both passed today; the latest is 12:00.
        let raw: [[String: Int]] = [
            ["Hour": 6, "Minute": 0],
            ["Hour": 12, "Minute": 0],
        ]
        let fire = LaunchAgentService.lastScheduledFireDate(from: raw, before: now)
        XCTAssertNotNil(fire)
        let expected = date(year: 2026, month: 7, day: 6, hour: 12, minute: 0)
        XCTAssertEqual(fire, expected)
    }

    func testNilRawYieldsNil() {
        XCTAssertNil(LaunchAgentService.lastScheduledFireDate(from: nil, before: referenceNow()))
    }

    func testGarbageRawYieldsNil() {
        let garbage: Any = "every so often"
        XCTAssertNil(LaunchAgentService.lastScheduledFireDate(from: garbage, before: referenceNow()))
    }

    /// S1 (security review): the outer loop over calendar entries is capped at
    /// 64 so a plist with a pathologically large `StartCalendarInterval` array
    /// can't force unbounded `Calendar.nextDate` work. A 200-entry array must
    /// return promptly and its result must equal running only the first 64.
    func testUncappedEntryArrayIsBoundedAndMatchesPrefix() {
        let now = referenceNow()  // 14:30
        // 200 entries, all daily fires spaced one minute apart starting at
        // 00:00 — every one has already fired today, so the winner is
        // whichever entry has the LATEST hour/minute among those considered.
        let full: [[String: Int]] = (0..<200).map { i in
            ["Hour": i / 60, "Minute": i % 60]
        }
        let capped = Array(full.prefix(64))

        let fireFull = LaunchAgentService.lastScheduledFireDate(from: full, before: now)
        let fireCapped = LaunchAgentService.lastScheduledFireDate(from: capped, before: now)

        XCTAssertNotNil(fireFull)
        XCTAssertEqual(fireFull, fireCapped, "the 200-entry result must equal the 64-entry-prefix result")
    }

    // MARK: - AutomationHealth.evaluate

    private func input(
        label: String = "com.github.tonyyo11.jamf-reports-community.prod.freshness",
        displayName: String = "Freshness",
        enabled: Bool = true,
        profile: String = "prod",
        isMulti: Bool = false,
        expectedFire: Date?,
        lastRunFinishedAt: Date?,
        lastRunSuccess: Bool?,
        lastRunExitCode: Int32? = nil,
        activeSince: Date? = nil
    ) -> LaunchAgentService.ScheduleHealthInput {
        LaunchAgentService.ScheduleHealthInput(
            label: label,
            displayName: displayName,
            enabled: enabled,
            profile: profile,
            isMulti: isMulti,
            expectedFire: expectedFire,
            lastRunFinishedAt: lastRunFinishedAt,
            lastRunSuccess: lastRunSuccess,
            lastRunExitCode: lastRunExitCode,
            activeSince: activeSince
        )
    }

    func testFiredAndRecordedProducesNoIssue() {
        let now = referenceNow()
        let expected = date(year: 2026, month: 7, day: 6, hour: 6, minute: 0)
        // A run finished after the expected fire and succeeded.
        let recorded = date(year: 2026, month: 7, day: 6, hour: 6, minute: 5)
        let issues = AutomationHealth.evaluate(
            inputs: [input(expectedFire: expected, lastRunFinishedAt: recorded, lastRunSuccess: true)],
            now: now
        )
        XCTAssertTrue(issues.isEmpty)
    }

    func testExpectedFirePassedGraceWithNoArtifactIsOverdue() {
        let now = referenceNow()  // 14:30
        // Expected at 06:00, well past the 60-min grace, and no run ever recorded.
        let expected = date(year: 2026, month: 7, day: 6, hour: 6, minute: 0)
        let issues = AutomationHealth.evaluate(
            inputs: [input(expectedFire: expected, lastRunFinishedAt: nil, lastRunSuccess: nil)],
            now: now
        )
        XCTAssertEqual(issues.count, 1)
        XCTAssertEqual(issues.first?.kind, .overdue)
        XCTAssertEqual(issues.first?.expectedFire, expected)
    }

    func testArtifactAfterExpectedFireIsHealthy() {
        let now = referenceNow()
        let expected = date(year: 2026, month: 7, day: 6, hour: 6, minute: 0)
        // A run finished 2 minutes after the expected fire → the cycle is covered.
        let recorded = date(year: 2026, month: 7, day: 6, hour: 6, minute: 2)
        let issues = AutomationHealth.evaluate(
            inputs: [input(expectedFire: expected, lastRunFinishedAt: recorded, lastRunSuccess: true)],
            now: now
        )
        XCTAssertTrue(issues.isEmpty)
    }

    func testArtifactBeforeExpectedFireStaysOverdue() {
        let now = referenceNow()
        let expected = date(year: 2026, month: 7, day: 6, hour: 6, minute: 0)
        // The only recorded run is from YESTERDAY — it does not cover today's
        // fire, so today's missed cycle is still overdue.
        let recorded = date(year: 2026, month: 7, day: 5, hour: 6, minute: 5)
        let issues = AutomationHealth.evaluate(
            inputs: [input(expectedFire: expected, lastRunFinishedAt: recorded, lastRunSuccess: true)],
            now: now
        )
        XCTAssertEqual(issues.count, 1)
        XCTAssertEqual(issues.first?.kind, .overdue)
        XCTAssertEqual(issues.first?.lastRunFinishedAt, recorded)
    }

    func testArtifactSuccessFalseIsFailing() {
        let now = referenceNow()
        let expected = date(year: 2026, month: 7, day: 6, hour: 6, minute: 0)
        // Ran on time but the run failed.
        let recorded = date(year: 2026, month: 7, day: 6, hour: 6, minute: 5)
        let issues = AutomationHealth.evaluate(
            inputs: [input(expectedFire: expected, lastRunFinishedAt: recorded, lastRunSuccess: false)],
            now: now
        )
        XCTAssertEqual(issues.count, 1)
        XCTAssertEqual(issues.first?.kind, .failing)
    }

    func testDisabledScheduleNeverOverdue() {
        let now = referenceNow()
        let expected = date(year: 2026, month: 7, day: 6, hour: 6, minute: 0)
        let issues = AutomationHealth.evaluate(
            inputs: [input(
                enabled: false, expectedFire: expected,
                lastRunFinishedAt: nil, lastRunSuccess: false
            )],
            now: now
        )
        // Disabled schedules produce no overdue AND no failing issue.
        XCTAssertTrue(issues.isEmpty)
    }

    func testWithinGraceIsNotYetOverdue() {
        let now = referenceNow()  // 14:30
        // Expected at 14:00 — only 30 min ago, inside the 60-min grace.
        let expected = date(year: 2026, month: 7, day: 6, hour: 14, minute: 0)
        let issues = AutomationHealth.evaluate(
            inputs: [input(expectedFire: expected, lastRunFinishedAt: nil, lastRunSuccess: nil)],
            now: now
        )
        XCTAssertTrue(issues.isEmpty)
    }

    /// Mutation-sweep survivor s5m3: pins the grace BOUNDARY — a schedule whose
    /// expected fire is exactly `graceSeconds` ago is already overdue (`>=`,
    /// not `>`). One second inside the window is not.
    func testOverdueFiresAtExactGraceBoundary() {
        let now = referenceNow()
        let atBoundary = now.addingTimeInterval(-AutomationHealth.graceSeconds)
        let issues = AutomationHealth.evaluate(
            inputs: [input(expectedFire: atBoundary, lastRunFinishedAt: nil, lastRunSuccess: nil)],
            now: now
        )
        XCTAssertEqual(issues.first?.kind, .overdue,
                       "expected-fire exactly graceSeconds ago must already read overdue")

        let insideWindow = now.addingTimeInterval(-AutomationHealth.graceSeconds + 1)
        let none = AutomationHealth.evaluate(
            inputs: [input(expectedFire: insideWindow, lastRunFinishedAt: nil, lastRunSuccess: nil)],
            now: now
        )
        XCTAssertTrue(none.isEmpty, "one second inside the grace window is not overdue")
    }

    func testOverdueTakesPrecedenceOverFailing() {
        let now = referenceNow()
        let expected = date(year: 2026, month: 7, day: 6, hour: 6, minute: 0)
        // Last recorded run failed AND is from before today's expected fire, so
        // today's cycle is both missed and the last artifact is a failure —
        // overdue wins (the more urgent "nothing ran today" state).
        let recorded = date(year: 2026, month: 7, day: 5, hour: 6, minute: 5)
        let issues = AutomationHealth.evaluate(
            inputs: [input(expectedFire: expected, lastRunFinishedAt: recorded, lastRunSuccess: false)],
            now: now
        )
        XCTAssertEqual(issues.count, 1)
        XCTAssertEqual(issues.first?.kind, .overdue)
    }

    func testNilExpectedFireWithFailingArtifactIsFailing() {
        let now = referenceNow()
        // Manual/unparseable interval (no expected fire) but the last run failed.
        let recorded = date(year: 2026, month: 7, day: 6, hour: 6, minute: 5)
        let issues = AutomationHealth.evaluate(
            inputs: [input(expectedFire: nil, lastRunFinishedAt: recorded, lastRunSuccess: false)],
            now: now
        )
        XCTAssertEqual(issues.count, 1)
        XCTAssertEqual(issues.first?.kind, .failing)
    }

    // MARK: - Per-profile health-input filter (BUG 1)

    /// BUG 1: a DIFFERENT profile's user-built agent must NOT surface on this
    /// profile's Overview, while the global managed (isMulti) agent and this
    /// profile's own agents do.
    func testFilterKeepsMultiAndActiveProfileDropsOtherProfile() {
        let expected = date(year: 2026, month: 7, day: 6, hour: 6, minute: 0)
        let managed = input(
            label: "com.github.tonyyo11.jamf-reports-community.multi.managed-backup",
            displayName: "Managed Backup", profile: "", isMulti: true,
            expectedFire: expected, lastRunFinishedAt: nil, lastRunSuccess: nil
        )
        let otherProfile = input(
            label: "com.github.tonyyo11.jamf-reports-community.other.freshness",
            displayName: "Freshness", profile: "other", isMulti: false,
            expectedFire: expected, lastRunFinishedAt: nil, lastRunSuccess: nil
        )
        let activeProfile = input(
            label: "com.github.tonyyo11.jamf-reports-community.active.freshness",
            displayName: "Freshness", profile: "active", isMulti: false,
            expectedFire: expected, lastRunFinishedAt: nil, lastRunSuccess: nil
        )

        let filtered = LaunchAgentService.filterHealthInputs(
            [managed, otherProfile, activeProfile], forProfile: "active"
        )
        XCTAssertEqual(
            Set(filtered.map(\.label)),
            Set([managed.label, activeProfile.label]),
            "keeps the isMulti managed agent + the active profile's own agent"
        )
        XCTAssertFalse(
            filtered.contains { $0.label == otherProfile.label },
            "a different profile's user-built agent must not bleed onto this Overview"
        )
    }

    func testFilterEmptyProfileStillKeepsMultiOnly() {
        let managed = input(
            label: "com.x.multi.managed-scan", displayName: "Managed Scan",
            profile: "", isMulti: true,
            expectedFire: nil, lastRunFinishedAt: nil, lastRunSuccess: nil
        )
        let perProfile = input(
            label: "com.x.prod.scan", displayName: "Scan",
            profile: "prod", isMulti: false,
            expectedFire: nil, lastRunFinishedAt: nil, lastRunSuccess: nil
        )
        // A caller with no active profile ("") still sees the fleet-wide managed
        // agents but no per-profile agent (none has profile == "").
        let filtered = LaunchAgentService.filterHealthInputs(
            [managed, perProfile], forProfile: ""
        )
        XCTAssertEqual(filtered.map(\.label), [managed.label])
    }

    // MARK: - isMulti propagation (drives the fleet-wide copy)

    /// The `isMulti` flag from the input must reach the produced issue so the
    /// Overview's collecting line can label managed/multi agents as fleet-wide. The wording
    /// itself (`CollectingStatus.scheduleFaultText`) is pinned in `CollectingStatusTests`.
    func testEvaluatePropagatesIsMultiForOverdue() {
        let now = referenceNow()
        let expected = date(year: 2026, month: 7, day: 6, hour: 6, minute: 0)
        let issues = AutomationHealth.evaluate(
            inputs: [input(
                displayName: "Managed Backup", profile: "", isMulti: true,
                expectedFire: expected, lastRunFinishedAt: nil, lastRunSuccess: nil
            )],
            now: now
        )
        XCTAssertEqual(issues.first?.kind, .overdue)
        XCTAssertEqual(issues.first?.isMulti, true)
    }

    func testEvaluatePropagatesIsMultiForFailing() {
        let now = referenceNow()
        let recorded = date(year: 2026, month: 7, day: 6, hour: 6, minute: 5)
        let issues = AutomationHealth.evaluate(
            inputs: [input(
                displayName: "Managed Reports", profile: "", isMulti: true,
                expectedFire: nil, lastRunFinishedAt: recorded, lastRunSuccess: false
            )],
            now: now
        )
        XCTAssertEqual(issues.first?.kind, .failing)
        XCTAssertEqual(issues.first?.isMulti, true)
    }

    func testEvaluateDefaultsIsMultiFalseForPerProfileAgent() {
        let now = referenceNow()
        let expected = date(year: 2026, month: 7, day: 6, hour: 6, minute: 0)
        let issues = AutomationHealth.evaluate(
            inputs: [input(
                profile: "prod", isMulti: false,
                expectedFire: expected, lastRunFinishedAt: nil, lastRunSuccess: nil
            )],
            now: now
        )
        XCTAssertEqual(issues.first?.isMulti, false)
    }

    // MARK: - isManagedAgent (Run Now eligibility)

    func testIsManagedAgentTrueForReservedManagedLabel() {
        let issue = AutomationHealthIssue(
            label: ManagedAutomation.label(for: .scan),
            displayName: "Managed Scan",
            kind: .failing,
            isMulti: true,
            expectedFire: nil,
            lastRunFinishedAt: nil
        )
        XCTAssertTrue(issue.isManagedAgent)
    }

    func testIsManagedAgentFalseForHandBuiltPerProfileAgent() {
        let issue = AutomationHealthIssue(
            label: "com.github.tonyyo11.jamf-reports-community.prod.weekly-report",
            displayName: "Weekly Report",
            kind: .failing,
            isMulti: false,
            expectedFire: nil,
            lastRunFinishedAt: nil
        )
        XCTAssertFalse(issue.isManagedAgent)
    }

    // MARK: - Exit-code threading (#213: "why did it fail?")

    /// `ScheduledRunRecorder` writes `exit_code` into the per-run status JSON;
    /// before #213 nothing read it back, so a failing row could only ever say
    /// "Last run reported failure". Pin the decode boundary: a numeric value
    /// survives, anything else yields nil — never a bogus 0, which would read
    /// as "succeeded" and misname the cause.
    func testExitCodeValueDecodesRecorderIntegerPayload() {
        // The exact shape `ScheduledRunRecorder.writeStatusJSON` writes
        // (`Int(exitCode)`), round-tripped through JSONSerialization.
        let json = #"{"success": false, "exit_code": 3, "label": "x"}"#.data(using: .utf8)!
        let payload = ((try? JSONSerialization.jsonObject(with: json)) as? [String: Any]) ?? [:]
        XCTAssertEqual(LaunchAgentService.exitCodeValue(payload["exit_code"]), 3)
    }

    func testExitCodeValueAcceptsAllRealJamfCLICodes() {
        for code in Int32(0)...Int32(7) {
            XCTAssertEqual(LaunchAgentService.exitCodeValue(Int(code)), code)
        }
    }

    func testExitCodeValueMissingYieldsNilNotZero() {
        // An older status record with no `exit_code` key at all.
        let json = #"{"success": false, "finished_at": "2026-07-06T06:05:00Z"}"#
            .data(using: .utf8)!
        let payload = ((try? JSONSerialization.jsonObject(with: json)) as? [String: Any]) ?? [:]
        XCTAssertNil(LaunchAgentService.exitCodeValue(payload["exit_code"]))
        XCTAssertNil(LaunchAgentService.exitCodeValue(nil))
    }

    func testExitCodeValueGarbageYieldsNil() {
        XCTAssertNil(LaunchAgentService.exitCodeValue("not a number"))
        XCTAssertNil(LaunchAgentService.exitCodeValue([1, 2, 3]))
        XCTAssertNil(LaunchAgentService.exitCodeValue(["code": 3]))
        XCTAssertNil(LaunchAgentService.exitCodeValue(Double.nan))
        // Out of Int32 range — reject rather than wrap to a plausible-looking code.
        XCTAssertNil(LaunchAgentService.exitCodeValue(Int64(Int32.max) + 1))
    }

    /// JSON booleans bridge to `NSNumber`, so a malformed `"exit_code": true`
    /// must NOT read as 1 (a real jamf-cli network-failure code). Equally, the
    /// bool rejection must not swallow the genuine numeric 0/1.
    func testExitCodeValueRejectsBooleanButKeepsZeroAndOne() {
        let json = #"{"exit_code": true}"#.data(using: .utf8)!
        let payload = ((try? JSONSerialization.jsonObject(with: json)) as? [String: Any]) ?? [:]
        XCTAssertNil(LaunchAgentService.exitCodeValue(payload["exit_code"]))
        XCTAssertNil(LaunchAgentService.exitCodeValue(false))
        XCTAssertEqual(LaunchAgentService.exitCodeValue(1), 1)
        XCTAssertEqual(LaunchAgentService.exitCodeValue(0), 0)
    }

    /// The code must reach the produced issue — that's what lets the failing
    /// row render `CLIBridge.explainExit` instead of the generic wording.
    func testEvaluateThreadsExitCodeIntoFailingIssue() {
        let now = referenceNow()
        let recorded = date(year: 2026, month: 7, day: 6, hour: 6, minute: 5)
        let issues = AutomationHealth.evaluate(
            inputs: [input(
                expectedFire: nil, lastRunFinishedAt: recorded,
                lastRunSuccess: false, lastRunExitCode: 3
            )],
            now: now
        )
        XCTAssertEqual(issues.first?.kind, .failing)
        XCTAssertEqual(issues.first?.lastRunExitCode, 3)
    }

    /// A status record without a usable code still produces the issue; the row
    /// falls back to "Last run reported failure".
    func testEvaluateFailingIssueKeepsNilExitCodeWhenAbsent() {
        let now = referenceNow()
        let recorded = date(year: 2026, month: 7, day: 6, hour: 6, minute: 5)
        let issues = AutomationHealth.evaluate(
            inputs: [input(
                expectedFire: nil, lastRunFinishedAt: recorded,
                lastRunSuccess: false, lastRunExitCode: nil
            )],
            now: now
        )
        XCTAssertEqual(issues.first?.kind, .failing)
        XCTAssertNil(issues.first?.lastRunExitCode)
    }

    /// An overdue schedule never ran, so there is no exit code to show even if
    /// an older (pre-fire) artifact carried one.
    func testOverdueIssueCarriesNoExitCode() {
        let now = referenceNow()
        let expected = date(year: 2026, month: 7, day: 6, hour: 6, minute: 0)
        let stale = date(year: 2026, month: 7, day: 5, hour: 6, minute: 5)
        let issues = AutomationHealth.evaluate(
            inputs: [input(
                expectedFire: expected, lastRunFinishedAt: stale,
                lastRunSuccess: false, lastRunExitCode: 5
            )],
            now: now
        )
        XCTAssertEqual(issues.first?.kind, .overdue)
        XCTAssertNil(issues.first?.lastRunExitCode)
    }

    /// The row's copy is view-private; this pins the mapping it renders so a
    /// change to `explainExit` can't silently turn the cause back into a number.
    func testExplainExitNamesTheCauseForRecordedCodes() {
        let auth = CLIBridge.explainExit(3, operation: "Last run")
        XCTAssertTrue(auth.contains("401"), "auth failure must name the 401 cause")
        let denied = CLIBridge.explainExit(5, operation: "Last run")
        XCTAssertTrue(denied.contains("403"))
    }

    /// A user's own multi schedule could be named to LOOK managed
    /// ("managed-freshness-backup") — eligibility must be exact membership,
    /// never a prefix match, mirroring `ManagedAutomation.owns`.
    func testIsManagedAgentFalseForHandBuiltMultiLabelResemblingManaged() {
        let issue = AutomationHealthIssue(
            label: "com.github.tonyyo11.jamf-reports-community.multi.managed-freshness-backup",
            displayName: "My Schedule",
            kind: .overdue,
            isMulti: true,
            expectedFire: nil,
            lastRunFinishedAt: nil
        )
        XCTAssertFalse(issue.isManagedAgent)
    }

    // MARK: - "Never had a chance" (workspace younger than the expected fire)

    /// A brand-new workspace showed every schedule overdue: the 06:00 fire
    /// had "passed" for a folder that did not exist until 11:00. A fire from
    /// before `activeSince` was never missable.
    func testFireBeforeWorkspaceExistedIsNotOverdue() {
        let now = referenceNow()  // 14:30
        let expected = date(year: 2026, month: 7, day: 6, hour: 6, minute: 0)
        let created = date(year: 2026, month: 7, day: 6, hour: 11, minute: 0)
        let issues = AutomationHealth.evaluate(
            inputs: [input(expectedFire: expected, lastRunFinishedAt: nil,
                           lastRunSuccess: nil, activeSince: created)],
            now: now
        )
        XCTAssertTrue(issues.isEmpty, "a fire before the workspace existed is not a missed run")
    }

    func testFireAfterWorkspaceExistedIsStillOverdue() {
        let now = referenceNow()
        let expected = date(year: 2026, month: 7, day: 6, hour: 6, minute: 0)
        let created = date(year: 2026, month: 7, day: 5, hour: 11, minute: 0)
        let issues = AutomationHealth.evaluate(
            inputs: [input(expectedFire: expected, lastRunFinishedAt: nil,
                           lastRunSuccess: nil, activeSince: created)],
            now: now
        )
        XCTAssertEqual(issues.map(\.kind), [.overdue])
    }

    /// The rule silences only `.overdue`: a run that fired after the workspace
    /// appeared and failed is still a failure, exit code and all.
    func testFailingIsStillReportedWhenTheFirePredatesTheWorkspace() {
        let now = referenceNow()
        let expected = date(year: 2026, month: 7, day: 6, hour: 6, minute: 0)
        let created = date(year: 2026, month: 7, day: 6, hour: 11, minute: 0)
        let ran = date(year: 2026, month: 7, day: 6, hour: 12, minute: 0)
        let issues = AutomationHealth.evaluate(
            inputs: [input(expectedFire: expected, lastRunFinishedAt: ran,
                           lastRunSuccess: false, lastRunExitCode: 3, activeSince: created)],
            now: now
        )
        XCTAssertEqual(issues.map(\.kind), [.failing])
        XCTAssertEqual(issues.first?.lastRunExitCode, 3)
    }

    /// Boundary: a fire AT the creation instant is not before it — strict `<`.
    func testFireAtWorkspaceCreationInstantIsOverdue() {
        let now = referenceNow()
        let expected = date(year: 2026, month: 7, day: 6, hour: 6, minute: 0)
        let issues = AutomationHealth.evaluate(
            inputs: [input(expectedFire: expected, lastRunFinishedAt: nil,
                           lastRunSuccess: nil, activeSince: expected)],
            now: now
        )
        XCTAssertEqual(issues.map(\.kind), [.overdue])
    }

    // MARK: - wantsTicker gate on the collapsed ticker issue

    /// "Background item disabled" appeared with nothing scheduled: an
    /// unregistered ticker is the correct state then, not a fault.
    func testDisabledTickerIsNotAnIssueWhenNothingWantsIt() {
        for status in [TickerStatus.notRegistered, .requiresApproval] {
            let unwanted = AutomationHealth.evaluate(
                inputs: [], tickerStatus: status, wantsTicker: false, now: referenceNow()
            )
            XCTAssertTrue(unwanted.isEmpty, "\(status) with nothing scheduled")
            let wanted = AutomationHealth.evaluate(
                inputs: [], tickerStatus: status, wantsTicker: true, now: referenceNow()
            )
            XCTAssertEqual(wanted.map(\.kind), [.tickerDisabled], "\(status) with schedules")
        }
    }

    /// `wantsTicker` gates only the collapsed ticker issue; the per-schedule
    /// evaluation still runs on whatever inputs there are.
    func testWantsTickerFalseStillEvaluatesSchedules() {
        let now = referenceNow()
        let expected = date(year: 2026, month: 7, day: 6, hour: 6, minute: 0)
        let issues = AutomationHealth.evaluate(
            inputs: [input(expectedFire: expected, lastRunFinishedAt: nil, lastRunSuccess: nil)],
            tickerStatus: .notRegistered, wantsTicker: false, now: now
        )
        XCTAssertEqual(issues.map(\.kind), [.overdue])
    }

    func testASilentOrUnreadableTickerIsOneIssueAndTheRestAreNone() throws {
        let silent = try XCTUnwrap(AutomationHealth.silentTicker(.silent))
        XCTAssertEqual(silent.kind, .tickerSilent)
        XCTAssertEqual(silent.label, AutomationHealth.tickerLabel)
        XCTAssertNil(silent.reason)
        XCTAssertTrue(silent.rowDetail.contains("Restart this Mac"), silent.rowDetail)
        XCTAssertEqual(AutomationHealth.silentTicker(.noEvidence)?.kind, .tickerSilent)
        for verdict in [TickerWakeCheck.Verdict.unreadable, .notWritable(".tick.lock")] {
            let issue = try XCTUnwrap(AutomationHealth.silentTicker(verdict))
            XCTAssertEqual(issue.kind, .tickerUncheckable)
            XCTAssertTrue(issue.rowDetail.contains("cannot be"), issue.rowDetail)
            XCTAssertFalse(
                issue.rowDetail.localizedCaseInsensitiveContains("restart"), issue.rowDetail)
        }
        let unset = try XCTUnwrap(AutomationHealth.silentTicker(.notRegistered))
        XCTAssertEqual(unset.kind, .tickerSilent)
        XCTAssertTrue(unset.rowDetail.contains("not set up"), unset.rowDetail)
        for said in [
            TickerWakeCheck.Verdict.quiet, .notAllowed, .schedulesUnreadable, .noAnswer,
        ] {
            XCTAssertNil(AutomationHealth.silentTicker(said), "\(said) is said elsewhere")
        }
    }

    /// "Not allowed" is Login Items' answer; an item that was never registered says that, and
    /// waits out a registration that holds the lock.
    func testAnUnregisteredItemIsNotCalledNotAllowed() throws {
        func off(_ status: TickerStatus, lockHeld: Bool = false) -> AutomationHealthIssue? {
            AutomationHealth.evaluate(
                inputs: [], tickerStatus: status, wantsTicker: true, lockHeld: lockHeld).first
        }
        let unset = try XCTUnwrap(off(.notRegistered))
        XCTAssertEqual(unset.kind, .tickerDisabled, "the webhook card stays")
        XCTAssertTrue(unset.rowDetail.contains("not set up"), unset.rowDetail)
        XCTAssertFalse(unset.rowDetail.contains("paused until"), unset.rowDetail)
        XCTAssertNil(off(.notRegistered, lockHeld: true))
        XCTAssertNotNil(off(.requiresApproval, lockHeld: true))

        var policy = AutomationPolicy()
        policy.isManaged = true
        func note(_ status: TickerStatus, _ issues: [AutomationHealthIssue]) -> String? {
            tickerOffNoteText(
                policy: policy, hasHandBuilt: false, tickerStatus: status, issues: issues)
        }
        XCTAssertNil(note(.notRegistered, []), "no pass has said so yet")
        XCTAssertEqual(note(.notRegistered, [unset]), unset.rowDetail)
        XCTAssertEqual(note(.requiresApproval, [])?.contains("is not allowed"), true)
    }
}
