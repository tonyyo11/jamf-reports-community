import XCTest
@testable import JamfReports

/// The Overview's collecting line: lead order, the schedule fault that is never hidden, the
/// trailing facts, the actions, and the schedule wording carried over from the 2.6 banner.
final class CollectingStatusTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func hoursAgo(_ hours: Double) -> Date { now.addingTimeInterval(-hours * 3600) }

    private func issue(
        _ kind: AutomationHealthIssue.Kind, name: String = "Daily collect", multi: Bool = false,
        expected: Date? = nil, last: Date? = nil, exit: Int32? = nil,
        cause: RunFailureCause? = nil, reason: String? = nil, unreadableTime: Bool = false
    ) -> AutomationHealthIssue {
        AutomationHealthIssue(
            label: "l.\(name)", displayName: name, kind: kind, isMulti: multi,
            expectedFire: expected, lastRunFinishedAt: last, lastRunExitCode: exit,
            lastRunCause: cause, reason: reason, unreadableTime: unreadableTime)
    }

    /// Everything known, nothing wrong: lead 6.
    private func settled() -> CollectingStatus.Inputs {
        CollectingStatus.Inputs(
            cacheSource: .fresh, issues: [], scheduleCovered: true, now: now)
    }

    private func build(_ edit: (inout CollectingStatus.Inputs) -> Void) -> CollectingStatus? {
        var inputs = settled()
        edit(&inputs)
        return CollectingStatus.build(inputs)
    }

    // MARK: - What is announced

    func testANewCauseIsAChangeWorthSayingAndAMovingClockIsNot() {
        func status(_ cause: RunFailureCause, at date: Date) -> CollectingStatus? {
            build {
                $0.issues = [self.issue(.failing, last: self.hoursAgo(2), cause: cause)]
                $0.now = date
            }
        }
        let first = status(.timedOut, at: now)
        let later = status(.timedOut, at: now.addingTimeInterval(7200))
        XCTAssertNotEqual(first?.leadText, later?.leadText, "the text carries a time that moves")
        XCTAssertEqual(first?.changeKey, later?.changeKey)
        XCTAssertNotEqual(first?.changeKey, status(.diskFull, at: now)?.changeKey)
        XCTAssertNotEqual(first?.changeKey, build { $0.issues = [] }?.changeKey)
        let other = build {
            $0.issues = [self.issue(
                .failing, name: "Weekly report", last: self.hoursAgo(2), cause: .timedOut)]
        }
        XCTAssertNotEqual(first?.changeKey, other?.changeKey, "another schedule is at fault")
    }

    func testAFaultBehindAnotherLeadIsAnnouncedWithIt() {
        let collecting = build {
            $0.collecting = true
            $0.issues = [self.issue(.failing, cause: .timedOut)]
        }
        XCTAssertEqual(
            collecting?.announcement,
            "\(collecting?.leadText ?? ""). \(collecting?.fault ?? "no fault")")
    }

    func testAChangeUnderARefusedFolderIsAnnounced() {
        let refused = build { $0.folderNotUsed = "refused" }
        let failing = build {
            $0.folderNotUsed = "refused"
            $0.issues = [self.issue(.failing, cause: .timedOut)]
        }
        let another = build { $0.folderNotUsed = "another reason" }
        XCTAssertNotEqual(refused?.changeKey, failing?.changeKey, "a schedule fault appeared")
        XCTAssertNotEqual(refused?.changeKey, another?.changeKey, "the reason changed")
    }

    // MARK: - Leads

    func testEachLeadFromItsInputs() {
        XCTAssertEqual(build { $0.collecting = true }?.lead, .collectingNow)
        XCTAssertEqual(build { $0.cacheSource = .neverFetchedLive }?.lead, .neverCollected)
        XCTAssertEqual(build { $0.issues = [self.issue(.failing)] }?.lead, .scheduleFault)
        XCTAssertEqual(build { $0.cacheSource = .stale(at: self.hoursAgo(72)) }?.lead, .dataOld(days: 3))
        XCTAssertEqual(build { $0.scheduleCovered = false }?.lead, .noSchedule)
        XCTAssertEqual(build { _ in }?.lead, .onSchedule)
    }

    func testLeadOrder() {
        let everything: (inout CollectingStatus.Inputs) -> Void = {
            $0.collecting = true
            $0.cacheSource = .neverFetchedLive
            $0.issues = [self.issue(.overdue)]
            $0.scheduleCovered = false
        }
        XCTAssertEqual(build(everything)?.lead, .collectingNow)
        XCTAssertEqual(build { everything(&$0); $0.collecting = false }?.lead, .neverCollected)
        XCTAssertEqual(
            build { everything(&$0); $0.collecting = false; $0.cacheSource = .stale(at: self.hoursAgo(72)) }?.lead,
            .scheduleFault)
        XCTAssertEqual(
            build { $0.cacheSource = .stale(at: self.hoursAgo(72)); $0.scheduleCovered = false }?.lead,
            .dataOld(days: 3))
    }

    func testLeadWording() {
        XCTAssertEqual(CollectingStatus.leadText(.collectingNow), "Collecting now")
        XCTAssertEqual(CollectingStatus.leadText(.neverCollected), "No data collected yet")
        XCTAssertEqual(CollectingStatus.leadText(.dataOld(days: 1)), "Data is 1 day old")
        XCTAssertEqual(CollectingStatus.leadText(.dataOld(days: 4)), "Data is 4 days old")
        XCTAssertEqual(CollectingStatus.leadText(.noSchedule), "No schedule set")
        XCTAssertEqual(CollectingStatus.leadText(.onSchedule), "Collecting on schedule")
        // 36 to 48 hours is stale and still reads as a whole day.
        XCTAssertEqual(build { $0.cacheSource = .stale(at: self.hoursAgo(40)) }?.leadText, "Data is 1 day old")
    }

    // MARK: - Unknown inputs make no claim

    func testNoLeadUntilEveryInputBehindAClaimIsKnown() {
        XCTAssertNil(build { $0.cacheSource = nil })
        XCTAssertNil(build { $0.issues = nil })
        XCTAssertNil(build { $0.scheduleCovered = nil })
        // A collect in flight is known at once.
        XCTAssertEqual(
            build { $0.collecting = true; $0.cacheSource = nil; $0.issues = nil; $0.scheduleCovered = nil }?.lead,
            .collectingNow)
    }

    /// Coverage unknown with the issues read means the schedule list could not be read: no
    /// "on schedule" and no "No schedule set" on a guess, but the leads that do not rest on the
    /// list (data never collected, data old, a managed schedule's fault) still show.
    func testUnknownCoverageClaimsNothingAboutSchedulesAndHidesNothingElse() {
        XCTAssertNil(build { $0.scheduleCovered = nil })
        XCTAssertEqual(
            build { $0.scheduleCovered = nil; $0.cacheSource = .neverFetchedLive }?.lead,
            .neverCollected)
        XCTAssertEqual(
            build {
                $0.scheduleCovered = nil; $0.cacheSource = .stale(at: self.hoursAgo(72))
            }?.lead, .dataOld(days: 3))
        XCTAssertEqual(
            build { $0.scheduleCovered = nil; $0.issues = [self.issue(.failing)] }?.lead,
            .scheduleFault)
    }

    // MARK: - A schedule fault is never hidden

    func testFaultFollowsCollectingAndNeverCollectedAsASecondSentence() {
        let fault = "Automation is off — \(ProductName.display) is not allowed to run in the background. Open Automation to fix it."
        let off = [issue(.tickerDisabled)]
        let collecting = build { $0.collecting = true; $0.issues = off }
        XCTAssertEqual(collecting?.leadText, "Collecting now")
        XCTAssertEqual(collecting?.fault, fault)
        XCTAssertEqual(collecting?.actions, [.openAutomation])
        let never = build { $0.cacheSource = .neverFetchedLive; $0.issues = off }
        XCTAssertEqual(never?.fault, fault)
        XCTAssertEqual(never?.actions, [.collectNow, .openAutomation])
        // As the lead it is said once.
        let leading = build { $0.issues = off }
        XCTAssertEqual(leading?.leadText, fault)
        XCTAssertNil(leading?.fault)
    }

    // MARK: - Actions and tone

    func testActionsPerLead() {
        XCTAssertEqual(build { $0.collecting = true }?.actions, [])
        XCTAssertEqual(build { $0.cacheSource = .neverFetchedLive }?.actions, [.collectNow])
        XCTAssertEqual(build { $0.issues = [self.issue(.failing)] }?.actions, [.openAutomation, .collectNow])
        XCTAssertEqual(build { $0.cacheSource = .stale(at: self.hoursAgo(72)) }?.actions, [.collectNow])
        XCTAssertEqual(build { $0.scheduleCovered = false }?.actions, [.openAutomation])
        XCTAssertEqual(build { _ in }?.actions, [])
    }

    func testOpenAutomationIsAbsentWhenThatScreenIsHidden() {
        XCTAssertEqual(
            build { $0.issues = [self.issue(.failing)]; $0.canOpenAutomation = false }?.actions,
            [.collectNow])
        XCTAssertEqual(build { $0.scheduleCovered = false; $0.canOpenAutomation = false }?.actions, [])
    }

    func testOnlyFaultsAndOldDataWarn() {
        XCTAssertEqual(build { $0.issues = [self.issue(.failing)] }?.isWarning, true)
        XCTAssertEqual(build { $0.cacheSource = .stale(at: self.hoursAgo(72)) }?.isWarning, true)
        XCTAssertEqual(build { $0.collecting = true; $0.issues = [self.issue(.failing)] }?.isWarning, true)
        XCTAssertEqual(build { $0.scheduleCovered = false }?.isWarning, false)
        XCTAssertEqual(build { $0.cacheSource = .neverFetchedLive }?.isWarning, false)
        XCTAssertEqual(build { _ in }?.isWarning, false)
    }

    // MARK: - Trailing facts

    func testEveryFactShowsWithEveryLead() {
        let written = hoursAgo(2)
        let next = now.addingTimeInterval(3600)
        let facts = [
            "last collect \(CollectingStatus.relative(written, now: now))",
            "sources: 2 cached and 1 missing",
            "next due at or after \(FileDisplay.date(next))",
            "Mac-2 is running collect in this shared workspace.",
        ]
        let withFacts: (inout CollectingStatus.Inputs) -> Void = {
            $0.summaryWrittenAt = written
            $0.sources = ["a": "cache", "b": "cache", "c": "absent", "d": "live"]
            $0.nextDue = next
            $0.peerText = "Mac-2 is running collect in this shared workspace."
        }
        let leads: [(inout CollectingStatus.Inputs) -> Void] = [
            { $0.collecting = true },
            { $0.cacheSource = .neverFetchedLive },
            { $0.issues = [self.issue(.failing)] },
            { $0.cacheSource = .stale(at: self.hoursAgo(72)) },
            { $0.scheduleCovered = false },
            { _ in },
        ]
        for lead in leads {
            XCTAssertEqual(build { withFacts(&$0); lead(&$0) }?.facts, facts)
        }
    }

    func testNextDueIsLeftOutWhenUnknownPastOrBackgroundRunningIsOff() {
        XCTAssertEqual(build { _ in }?.facts, [])
        XCTAssertEqual(build { $0.nextDue = self.hoursAgo(1) }?.facts, [])
        XCTAssertEqual(
            build { $0.nextDue = self.now.addingTimeInterval(60); $0.issues = [self.issue(.tickerDisabled)] }?.facts,
            [])
    }

    func testAllLiveSourcesAddNoFact() {
        XCTAssertEqual(build { $0.sources = ["a": "live"] }?.facts, [])
    }

    // MARK: - Demo

    func testDemoIsOnScheduleWithNoActions() {
        let demo = build {
            $0.demo = true
            $0.cacheSource = nil
            $0.issues = nil
            $0.scheduleCovered = nil
        }
        XCTAssertEqual(demo?.lead, .onSchedule)
        XCTAssertEqual(demo?.actions, [])
        // The issues block's heading names the figures' day; the line does not repeat it.
        XCTAssertEqual(demo?.facts, [])
    }

    // MARK: - Schedule wording, as the 2.6 banner worded it

    func testOverdueWording() {
        let expected = hoursAgo(5), last = hoursAgo(29)
        let when = CollectingStatus.relative(expected, now: now)
        let ago = CollectingStatus.relative(last, now: now)
        XCTAssertEqual(
            CollectingStatus.scheduleFaultText([issue(.overdue, expected: expected, last: last)], now: now),
            "Scheduled run overdue — Daily collect should have run \(when); last success \(ago).")
        XCTAssertEqual(
            CollectingStatus.scheduleFaultText(
                [issue(.overdue), issue(.overdue, name: "b"), issue(.failing, name: "c")], now: now),
            "Scheduled run overdue — Daily collect should have run on schedule; last success never (+1 more).")
        XCTAssertEqual(
            CollectingStatus.scheduleFaultText(
                [issue(.overdue, name: "Managed Backup", multi: true, expected: expected, last: last)], now: now),
            "Managed automation (all profiles) — \(WorkspaceStore.fleetWideDisplayName("Managed Backup")) should have run \(when); last success \(ago).")
    }

    func testFailingAndCannotRunWording() {
        let last = hoursAgo(3)
        let ago = CollectingStatus.relative(last, now: now)
        XCTAssertEqual(
            CollectingStatus.scheduleFaultText([issue(.failing, last: last)], now: now),
            "Daily collect failed on its last run \(ago) — check Automation.")
        XCTAssertEqual(
            CollectingStatus.scheduleFaultText(
                [issue(.failing, last: last, exit: 3), issue(.failing, name: "b")], now: now),
            "Daily collect failed \(ago) (+1 more). \(CLIBridge.explainExit(3, operation: "Last run"))")
        XCTAssertEqual(
            CollectingStatus.scheduleFaultText(
                [issue(.failing, reason: "This profile has no Jamf Pro login.")], now: now),
            "Daily collect can't run. This profile has no Jamf Pro login.")
        XCTAssertEqual(
            CollectingStatus.scheduleFaultText(
                [issue(.failing, reason: "Bad time.", unreadableTime: true)], now: now),
            "Daily collect: Bad time.")
        XCTAssertEqual(
            CollectingStatus.scheduleFaultText(
                [issue(.failing, reason: "Bad time.", unreadableTime: true),
                 issue(.failing, name: "b")], now: now),
            "Daily collect (+1 more): Bad time.")
        XCTAssertEqual(
            CollectingStatus.scheduleFaultText(
                [issue(.failing, name: "Managed Backup", multi: true, last: last)], now: now),
            "Managed automation (all profiles) — \(WorkspaceStore.fleetWideDisplayName("Managed Backup")) failed on its last run \(ago) — check Automation.")
    }

    /// A failed run that recorded why says why, in the place of the exit code's guess.
    func testAFailingRunNamesItsRecordedCause() {
        let last = hoursAgo(3)
        let ago = CollectingStatus.relative(last, now: now)
        XCTAssertEqual(
            CollectingStatus.scheduleFaultText(
                [issue(.failing, last: last, exit: 1, cause: .signInRejected)], now: now),
            "Daily collect failed \(ago). "
                + RunFailureCause.signInRejected.text(operation: "Last run"))
    }

    /// "Next due" stays while the item only cannot be checked, and an item that is not set up
    /// is not called "not allowed".
    func testTheItemsOtherAnswers() throws {
        let cannot = try XCTUnwrap(AutomationHealth.silentTicker(.unreadable))
        let unset = try XCTUnwrap(AutomationHealth.evaluate(
            inputs: [], tickerStatus: .notRegistered, wantsTicker: true).first)
        func facts(_ issue: AutomationHealthIssue) -> [String]? {
            build { $0.nextDue = self.now.addingTimeInterval(60); $0.issues = [issue] }?.facts
        }
        XCTAssertEqual(facts(cannot)?.count, 1)
        XCTAssertEqual(facts(unset), [])
        XCTAssertEqual(
            CollectingStatus.scheduleFaultText([unset], now: now), unset.rowDetail)
        XCTAssertEqual(
            CollectingStatus.scheduleFaultText([cannot], now: now), cannot.rowDetail)
    }

    func testBackgroundRunningOffOutranksEverySchedule() {
        XCTAssertEqual(
            CollectingStatus.scheduleFaultText([issue(.overdue), issue(.tickerDisabled)], now: now),
            "Automation is off — \(ProductName.display) is not allowed to run in the background. Open Automation to fix it.")
    }

    func testSentenceJoinsLeadFaultAndFacts() {
        let status = build {
            $0.collecting = true
            $0.issues = [self.issue(.failing, reason: "No login.")]
        }
        XCTAssertEqual(
            status?.sentence,
            "Collecting now. Daily collect can't run. No login.")
    }

    /// A summary written after the line's clock read is "now", never "in 23 seconds".
    func testAWriteTimeAfterNowReadsAsNow() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertEqual(CollectingStatus.relative(now.addingTimeInterval(23), now: now),
                       CollectingStatus.relative(now, now: now))
    }

    func testRunsNotStartingIsTheFaultAndHidesTheNextDueDate() throws {
        let silent = try XCTUnwrap(AutomationHealth.silentTicker(.silent))
        let status = build {
            $0.issues = [silent]
            $0.nextDue = self.now.addingTimeInterval(60)
        }
        XCTAssertEqual(status?.leadText, silent.rowDetail)
        XCTAssertEqual(status?.facts, [])
    }
}
