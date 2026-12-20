import XCTest
@testable import JamfReports

/// Where the change counts show (wave B2a): the digest's `Changes` fact, the Overview's
/// "Since last collect" section and the demo fleet's figures.
@MainActor
final class FleetChangeSurfaceTests: XCTestCase {

    private func day(
        _ date: String, changes: FleetChangeSummary? = nil, agents: [String: Double]? = nil
    ) throws -> DailySummary {
        var json = #"{"date":"\#(date)","totalDevices":10,"source":"jamf-cli""#
        if let agents {
            let data = try JSONSerialization.data(withJSONObject: agents)
            json += #","securityAgentCoverage":"# + String(decoding: data, as: UTF8.self)
        }
        var summary = try SummaryJSONParser.decode(Data((json + "}").utf8))
        summary.changes = changes
        return summary
    }

    private let counts = FleetChangeSummary(computers: ComputerChanges(
        currentCount: 10, priorCount: 9, joined: 2, left: 1, osChanged: 0, becameStale: 0,
        noLongerStale: 0, fileVaultOff: 1, fileVaultStoppedReporting: 0))

    // MARK: - Digest

    func testChangesTextForms() {
        XCTAssertEqual(ScheduledRunSignals.changesText(counts),
                       "2 enrolled, 1 removed, 1 FileVault off")
        let none = FleetChangeSummary(computers: ComputerChanges(
            currentCount: 3, priorCount: 3, joined: 0, left: 0, osChanged: 0, becameStale: 0,
            noLongerStale: 0, fileVaultOff: 0, fileVaultStoppedReporting: 0))
        XCTAssertEqual(ScheduledRunSignals.changesText(none), "No changes")
        var partly = none
        partly.computers?.becameStale = nil
        partly.computers?.noLongerStale = nil
        XCTAssertEqual(ScheduledRunSignals.changesText(partly),
                       "Mac counts not measured: went stale, came back",
                       "never No changes with a gap")
        var moved = none
        moved.computers?.osChanged = 4
        XCTAssertEqual(ScheduledRunSignals.changesText(moved), "4 macOS changed")
        let unreadable = FleetChangeSummary(computers: ComputerChanges(baselineUnreadable: true))
        XCTAssertEqual(ScheduledRunSignals.changesText(unreadable), "Mac changes not measured")
        let rules = FleetChangeSummary(benchmarks: BenchmarkChanges(newlyFailing: 3))
        XCTAssertEqual(ScheduledRunSignals.changesText(rules), "3 benchmark rules newly failing")
        XCTAssertEqual(ScheduledRunSignals.changesText(
            FleetChangeSummary(benchmarks: BenchmarkChanges(newlyFailing: 1))),
                       "1 benchmark rule newly failing")
        XCTAssertNil(ScheduledRunSignals.changesText(
            FleetChangeSummary(benchmarks: BenchmarkChanges(newlyFailing: 0))), "0 left out")
        XCTAssertEqual(ScheduledRunSignals.changesText(FleetChangeSummary(
            benchmarks: BenchmarkChanges(baselineUnreadable: true),
            patch: PatchChanges(baselineUnreadable: true))),
                       "patch policy failures not measured; benchmark rules not measured")
        XCTAssertNil(ScheduledRunSignals.changesText(FleetChangeSummary()))

        // Combined parts: one part's "not measured" never reads onto another's count.
        var partlyWithPatch = partly
        partlyWithPatch.patch = PatchChanges(startedFailing: 2, stoppedFailing: 0)
        XCTAssertEqual(ScheduledRunSignals.changesText(partlyWithPatch),
                       "Mac counts not measured: went stale, came back; "
                           + "2 patch policy failures started")
        var quietWithPatch = none
        quietWithPatch.patch = PatchChanges(startedFailing: 2)
        XCTAssertEqual(ScheduledRunSignals.changesText(quietWithPatch),
                       "No Mac changes; 2 patch policy failures started")
        var movedWithRules = moved
        movedWithRules.benchmarks = BenchmarkChanges(newlyFailing: 1)
        XCTAssertEqual(ScheduledRunSignals.changesText(movedWithRules),
                       "4 macOS changed; 1 benchmark rule newly failing")
        var quietWithZeroPatch = none
        quietWithZeroPatch.patch = PatchChanges(startedFailing: 0, stoppedFailing: 0)
        XCTAssertEqual(ScheduledRunSignals.changesText(quietWithZeroPatch), "No changes",
                       "an all-zero patch part adds nothing, so the Macs are alone")
    }

    func testUnreadableBenchmarkAndPatchPartsShowCouldNotBeRead() throws {
        let built = try XCTUnwrap(OverviewChanges.build(summaries: [try day(
            "2026-11-02", changes: FleetChangeSummary(
                benchmarks: BenchmarkChanges(baselineUnreadable: true,
                                             baselineUnreadableReason: .tooLarge),
                patch: PatchChanges(currentStamp: "20261102T060000",
                                    baselineUnreadable: true)))], format: .standard))
        XCTAssertEqual(built.benchmarkRow?.value, "Could not be read: over the read limit")
        XCTAssertNil(built.benchmarkRow?.opens)
        XCTAssertEqual(built.patchRows.map(\.value), ["Could not be read", "Could not be read"])
        XCTAssertTrue(built.patchRows.allSatisfy { $0.filter == nil })
        XCTAssertEqual(built.patchRows.map(\.id), ["patchStarted", "patchNoLongerListed"],
                       "keyed on the kind, never the translated label")
        XCTAssertFalse(BenchmarkChanges(newlyFailing: 1, baselineUnreadable: true).isValid)
        XCTAssertFalse(PatchChanges(startedFailing: 1, baselineUnreadable: true).isValid)
    }

    func testChangesFactFullDetailOnly() {
        let full = successFacts(detail: .full, profile: "p", mode: .snapshotOnly,
                                artifact: nil, sheetFailures: 0, changes: counts)
        XCTAssertEqual(full.last?.label, "Changes")
        let minimal = successFacts(detail: .minimal, profile: "p", mode: .snapshotOnly,
                                   artifact: nil, sheetFailures: 0, changes: counts)
        XCTAssertFalse(minimal.contains { $0.label == "Changes" })
    }

    func testDigestChangesOnlyWhenNewestIsToday() throws {
        let summaries = [try day("2026-11-01", changes: counts), try day("2026-11-02")]
        XCTAssertNil(ScheduledRunSignals.digestChanges(summaries: summaries, today: "2026-11-02"))
        XCTAssertNil(ScheduledRunSignals.digestChanges(summaries: summaries, today: "2026-11-03"))
        XCTAssertEqual(ScheduledRunSignals.digestChanges(
            summaries: [try day("2026-11-02", changes: counts)], today: "2026-11-02"), counts)
    }

    /// A day dated after today is no more today's news than an older one: the day dated today
    /// is the one read, whatever follows it.
    func testDigestChangesReadTheDayDatedTodayNotALaterOne() throws {
        let summaries = [try day("2026-11-01"), try day("2026-11-02", changes: counts),
                         try day("2026-11-03")]
        XCTAssertEqual(
            ScheduledRunSignals.digestChanges(summaries: summaries, today: "2026-11-02"), counts)
    }

    func testTheDayDatedTodayIsFoundWithItsHistoryAndALaterDayIsNoted() throws {
        let summaries = [try day("2026-11-01"), try day("2026-11-02"), try day("2026-11-03")]
        let found = try XCTUnwrap(ScheduledRunSignals.dayDated("2026-11-02", in: summaries))
        XCTAssertEqual(found.current.date, "2026-11-02")
        XCTAssertEqual(found.history.map(\.date), ["2026-11-01", "2026-11-02"],
                       "the history ends at today, so a drop rule's prior is an earlier day")
        XCTAssertNil(ScheduledRunSignals.dayDated("2026-11-04", in: summaries))
        let note = try XCTUnwrap(
            ScheduledRunSignals.laterDayNote(
                in: summaries, today: "2026-11-02", by: "the digest"))
        XCTAssertTrue(note.contains("2026-11-03") && note.hasPrefix("[warn]"), note)
        XCTAssertNil(ScheduledRunSignals.laterDayNote(
            in: summaries, today: "2026-11-03", by: "the digest"))
    }

    // MARK: - Overview

    func testOverviewChangesUsesNewestPartAndAgentShares() throws {
        let summaries = [
            try day("2026-10-31", agents: ["Falcon": 40, "Santa": 90, "Old": 10]),
            try day("2026-11-01", changes: counts),
            try day("2026-11-02", agents: ["Santa": 90.04, "Falcon": 43, "New": 70]),
        ]
        let built = try XCTUnwrap(OverviewChanges.build(summaries: summaries, format: .standard))
        XCTAssertEqual(built.day, "2026-11-01")
        XCTAssertEqual(built.computerRows.first?.value, "2")
        XCTAssertEqual(
            built.agents,
            [OverviewChanges.Row(label: "Falcon", value: "40.0% → 43.0%", agent: "Falcon")],
            "one-sided and unchanged agents are left out; a rise is not worse")
        XCTAssertEqual(built.agentsSince, "2026-10-31")
        XCTAssertNil(OverviewChanges.build(summaries: [try day("2026-11-02")], format: .standard))
    }

    /// A zero folds, a worsening is marked, and absence never folds; the Mac block names the
    /// day it compares with.
    func testQuietRowsFoldAndWorseningIsMarked() throws {
        let changes = OverviewChanges(
            day: "2026-12-13",
            computers: ComputerChanges(
                baselineStamp: "20261212T060000", joined: 0, left: 0, osChanged: 2, becameStale: 3,
                noLongerStale: 1, fileVaultOff: 0),
            benchmarks: nil, patch: nil, agents: [])
        let rows = Dictionary(uniqueKeysWithValues: changes.computerRows.map { ($0.id, $0) })
        XCTAssertEqual(rows["joined"]?.value, "No change")
        XCTAssertEqual(rows["joined"]?.quiet, true)
        XCTAssertEqual(rows["becameStale"]?.worse, true, "more stale Macs is worse")
        XCTAssertEqual(rows["noLongerStale"]?.worse, false, "an improvement stays neutral")
        XCTAssertEqual(rows["osChanged"]?.worse, false, "no good direction")
        XCTAssertEqual(rows["fileVaultStoppedReporting"]?.value, "Not measured")
        XCTAssertEqual(rows["fileVaultStoppedReporting"]?.quiet, false, "absence stays in view")
        XCTAssertEqual(changes.computersSince, "2026-12-12")
        let (moved, quiet) = OverviewChanges.split(changes.computerRows)
        XCTAssertEqual(moved.map(\.id), ["becameStale", "noLongerStale", "fileVaultStoppedReporting",
                                          "osChanged"])
        XCTAssertEqual(quiet.map(\.id), ["joined", "left", "fileVaultOff"])
        XCTAssertEqual(OverviewChanges.foldLabel(quiet: 3, anyMoved: true, since: "Dec 12"),
                       "3 more unchanged")
        XCTAssertEqual(OverviewChanges.foldLabel(quiet: 7, anyMoved: false, since: "Dec 12"),
                       "No change since Dec 12")
        XCTAssertEqual(OverviewChanges.foldLabel(quiet: 7, anyMoved: false, since: nil), "No change")
    }

    func testOverviewRowsAndNotes() {
        let notMeasured = OverviewChanges(
            day: "d", computers: ComputerChanges(joined: 1, left: 0), benchmarks: nil, patch: nil, agents: [])
        XCTAssertTrue(notMeasured.computerRows.contains {
            $0.label == "Went stale" && $0.value == "Not measured" })
        let tooLarge = OverviewChanges(
            day: "d", computers: ComputerChanges(
                baselineUnreadable: true, baselineUnreadableReason: .tooLarge),
            benchmarks: nil, patch: nil, agents: [])
        XCTAssertTrue(tooLarge.computerRows.isEmpty)
        XCTAssertEqual(tooLarge.computerNote, "Could not be read: over the read limit")
        let undecodable = OverviewChanges(
            day: "d", computers: ComputerChanges(
                baselineUnreadable: true, baselineUnreadableReason: .undecodable),
            benchmarks: nil, patch: nil, agents: [])
        XCTAssertEqual(undecodable.computerNote, "Could not be read: the file did not decode")
    }

    // MARK: - Days placed by the computers list alone

    private static let twoDaysNote = "Left-out Macs on 2026-11-02 and 2026-11-01 were placed by "
        + "the computers list alone: no readable device-compliance file for that day"

    /// A stored summary of 2026-11-02 whose Mac counts were taken under the unmanaged scope;
    /// `extra` adds keys to the computers part.
    private func storedSummary(_ extra: String) throws -> DailySummary {
        let json = #"{"date":"2026-11-02","totalDevices":10,"source":"jamf-cli","changes":"#
            + #"{"computers":{"current_stamp":"20261102T060000","#
            + #""baseline_stamp":"20261101T060000","current_count":10,"prior_count":9,"#
            + #""joined":1,"left":0,"scope":"\#(RecordedFleetScope.unmanagedOut)""# + extra + "}}}"
        return try SummaryJSONParser.decode(Data(json.utf8))
    }

    private func storedChanges(_ extra: String) throws -> OverviewChanges {
        try XCTUnwrap(OverviewChanges.build(
            summaries: [try storedSummary(extra)], format: .standard))
    }

    /// The digest sets the sentence after the Mac counts and before the next part, each with
    /// the digest's "; ".
    func testTheDigestSetsTheDaysNoteBetweenTheMacCountsAndTheNextPart() {
        var computers = ComputerChanges(
            currentStamp: "20261102T060000", baselineStamp: "20261101T060000",
            currentCount: 3, priorCount: 2, joined: 1, left: 0, osChanged: 0, becameStale: 0,
            noLongerStale: 0, fileVaultOff: 0, fileVaultStoppedReporting: 0)
        computers.scope = RecordedFleetScope.unmanagedOut
        computers.leftScope = 0
        computers.enteredScope = 0
        computers.unkeyedDays = ["2026-11-02", "2026-11-01"]
        let changes = FleetChangeSummary(
            computers: computers, patch: PatchChanges(startedFailing: 2))
        XCTAssertEqual(
            ScheduledRunSignals.changesText(changes),
            "1 enrolled; " + Self.twoDaysNote + "; 2 patch policy failures started")
    }

    func testTheOverviewNamesTheDaysTheComputersListAlonePlaced() throws {
        let both = try storedChanges(#","unkeyed_days":["2026-11-02","2026-11-01"]"#)
        XCTAssertEqual(both.computerNote, Self.twoDaysNote)
        let one = try storedChanges(#","unkeyed_days":["2026-11-01"]"#)
        XCTAssertEqual(
            one.computerNote,
            "Left-out Macs on 2026-11-01 were placed by the computers list alone: "
                + "no readable device-compliance file for that day")
    }

    func testTheOverviewNamesNoDayWhenTheFieldIsAbsentOrEmpty() throws {
        for extra in ["", #","unkeyed_days":[]"#] {
            let changes = try storedChanges(extra)
            XCTAssertEqual(changes.computersSince, "2026-11-01", "the part decoded: \(extra)")
            XCTAssertNil(changes.computerNote, extra)
        }
    }

    /// A large change and a day placed by the list alone are two notes; neither hides the other.
    func testTheDaysNoteShowsBesideTheLargeChangeNote() throws {
        let changes = try storedChanges(
            #","large_change_percent":40,"unkeyed_days":["2026-11-02"]"#)
        let lines = try XCTUnwrap(changes.computerNote).components(separatedBy: "\n")
        XCTAssertEqual(lines.count, 2, "\(lines)")
        XCTAssertTrue(lines.first?.hasPrefix("Large change: 40%") == true, "\(lines)")
        XCTAssertEqual(
            lines.last,
            "Left-out Macs on 2026-11-02 were placed by the computers list alone: "
                + "no readable device-compliance file for that day")
    }

    /// Present builds its "What changed" card from the presenting copy of the summaries, with
    /// no Mobile part and no links; the days survive each step.
    func testPresentsChangesCardCarriesTheDays() throws {
        let presenting = try storedSummary(#","unkeyed_days":["2026-11-02","2026-11-01"]"#)
            .forPresenting()
        let built = try XCTUnwrap(OverviewChanges.build(summaries: [presenting], format: .standard))
        let card = try XCTUnwrap(built.withoutMobile()).withoutLinks()
        XCTAssertTrue(card.linksRemoved)
        XCTAssertEqual(card.computerNote, Self.twoDaysNote)
    }

    func testWithoutLinksDropsEveryFilterAndOpensButKeepsTheFigures() {
        let full = OverviewChanges(
            day: "d",
            computers: ComputerChanges(
                currentStamp: "20261102T060000", baselineStamp: "20261101T060000",
                currentCount: 5, priorCount: 4, joined: 2, left: 1, osChanged: 1, becameStale: 1,
                noLongerStale: 1, fileVaultOff: 1, fileVaultStoppedReporting: 1),
            benchmarks: BenchmarkChanges(newlyFailing: 3),
            patch: PatchChanges(
                currentStamp: "20261102T060000", baselineStamp: "20261101T060000",
                startedFailing: 2, stoppedFailing: 1, computersStamp: "20261102T060000"),
            agents: [OverviewChanges.Row(label: "Falcon", value: "40.0% → 43.0%")])
        let rows = { (c: OverviewChanges) in
            c.computerRows + c.patchRows + (c.benchmarkRow.map { [$0] } ?? []) }
        XCTAssertTrue(rows(full).contains { $0.filter != nil }, "fixture must carry a link")
        XCTAssertTrue(rows(full).contains { $0.opens != nil })
        let plain = full.withoutLinks()
        XCTAssertTrue(plain.linksRemoved)
        XCTAssertFalse(full.linksRemoved)
        XCTAssertTrue(rows(plain).allSatisfy { $0.filter == nil && $0.opens == nil })
        XCTAssertEqual(rows(plain).map(\.value), rows(full).map(\.value))
        XCTAssertEqual(rows(plain).map(\.label), rows(full).map(\.label))
    }

    func testChangesSectionPlacementAndAvailability() {
        XCTAssertEqual(OverviewSection.allCases.prefix(2), [.aiInsight, .changes])
        XCTAssertTrue(OverviewSection.changes.availability(in: .mixed).isShown)
        XCTAssertEqual(OverviewSection.changes.availability(in: .mixed, hasJamfPro: false).reason,
                       "Needs Jamf Pro.")
        XCTAssertTrue(OverviewSection.changes.availability(in: .mobileOnly).isShown,
                      "mobile figures compare too")
    }

    func testSavedLayoutGetsChangesAtTheEnd() {
        let saved = OverviewSection.allCases.filter { $0 != .changes }
        XCTAssertEqual(OverviewLayout(order: saved).order.last, .changes)
    }

    // MARK: - Patch (B2b)

    private let patch = FleetChangeSummary(patch: PatchChanges(
        currentStamp: "20261101T060000", startedFailing: 2, stoppedFailing: 0,
        leftOut: 0, notInComputers: 0))

    func testPatchDigestText() {
        XCTAssertEqual(ScheduledRunSignals.changesText(patch), "2 patch policy failures started")
        let quiet = FleetChangeSummary(patch: PatchChanges(startedFailing: 0, stoppedFailing: 0))
        XCTAssertNil(ScheduledRunSignals.changesText(quiet), "an all-zero part adds nothing")
    }

    /// Mac counts come every two days and patch scans weekly: each part is read from the
    /// newest summary that has it, in both directions.
    func testEachPartComesFromTheNewestSummaryThatHasIt() throws {
        let built = try XCTUnwrap(OverviewChanges.build(summaries: [
            try day("2026-11-01", changes: patch),
            try day("2026-11-02", changes: counts),
        ], format: .standard))
        XCTAssertEqual(built.day, "2026-11-02")
        XCTAssertEqual(built.patchRows.first?.value, "2")
        XCTAssertEqual(built.patchScanDay, "2026-11-01")

        let mirrored = try XCTUnwrap(OverviewChanges.build(summaries: [
            try day("2026-11-01", changes: counts),
            try day("2026-11-02", changes: patch),
        ], format: .standard))
        XCTAssertEqual(mirrored.day, "2026-11-01", "a patch-only day keeps the Mac rows")
        XCTAssertEqual(mirrored.computerRows.first?.value, "2")
    }

    func testBenchmarkRulesFromAnotherDayAreNotShown() throws {
        let rules = FleetChangeSummary(benchmarks: BenchmarkChanges(newlyFailing: 3))
        let built = try XCTUnwrap(OverviewChanges.build(summaries: [
            try day("2026-10-20", changes: rules), try day("2026-11-02", changes: counts),
        ], format: .standard))
        XCTAssertNil(built.benchmarks, "an older day's rules are not this comparison")
        XCTAssertNil(built.benchmarkRow)
        let same = try XCTUnwrap(OverviewChanges.build(summaries: [
            try day("2026-11-02", changes: FleetChangeSummary(
                computers: counts.computers, benchmarks: rules.benchmarks)),
        ], format: .standard))
        XCTAssertEqual(same.benchmarkRow?.value, "3")
    }

    func testOldPatchPartIsNotShown() throws {
        let built = try XCTUnwrap(OverviewChanges.build(summaries: [
            try day("2026-10-10", changes: patch),
            try day("2026-10-30", changes: counts),
        ], format: .standard))
        XCTAssertNil(built.patch)
        XCTAssertTrue(built.patchRows.isEmpty)
    }

    func testPatchAgeLimitBoundary() throws {
        func shows(_ patchDay: String) throws -> Bool {
            let built = try XCTUnwrap(OverviewChanges.build(summaries: [
                try day(patchDay, changes: patch), try day("2026-11-10", changes: counts),
            ], format: .standard))
            return built.patch != nil
        }
        XCTAssertTrue(try shows("2026-11-02"), "8 days is within the limit")
        XCTAssertFalse(try shows("2026-11-01"), "9 days is past it")
    }

    func testPatchRowsOnlyWithAPart() throws {
        let built = try XCTUnwrap(OverviewChanges.build(
            summaries: [try day("2026-11-02", changes: counts)], format: .standard))
        XCTAssertTrue(built.patchRows.isEmpty)
        XCTAssertNil(built.patchScanDay)
    }

    // MARK: - Opening the Macs (B2c)

    private let stamped = ComputerChanges(
        currentStamp: "20261102T060000", baselineStamp: "20261101T060000",
        currentCount: 10, priorCount: 9, joined: 2, left: 1, osChanged: 0, becameStale: nil,
        noLongerStale: 0, fileVaultOff: 1, fileVaultStoppedReporting: 0)

    func testOnlyACountAboveZeroOpensTheMacs() throws {
        let built = try XCTUnwrap(OverviewChanges.build(
            summaries: [try day("2026-11-02", changes: FleetChangeSummary(
                computers: stamped, benchmarks: BenchmarkChanges(newlyFailing: 0)))],
            format: .standard))
        let byLabel = Dictionary(uniqueKeysWithValues: built.computerRows.map { ($0.label, $0) })
        XCTAssertEqual(byLabel["Enrolled"]?.filter?.kind, .joined)
        XCTAssertEqual(byLabel["Removed"]?.filter?.kind, .left)
        XCTAssertEqual(byLabel["FileVault turned off"]?.filter?.kind, .fileVaultOff)
        XCTAssertNil(byLabel["macOS version changed"]?.filter, "0")
        XCTAssertNil(byLabel["Went stale"]?.filter, "not measured")
        XCTAssertNil(built.benchmarkRow?.opens, "0 rules opens nothing")
        let info = try XCTUnwrap(OverviewChangesCard.navigation(for: try XCTUnwrap(byLabel["Enrolled"])))
        XCTAssertEqual(info["tab"], Tab.devices.rawValue)
        XCTAssertEqual(DeviceQuery(userInfo: info)?.predicates,
                       byLabel["Enrolled"].flatMap(\.filter).map { [.change($0)] })
        XCTAssertNil(OverviewChangesCard.navigation(for: try XCTUnwrap(byLabel["Went stale"])))
    }

    func testUnreadableCountsAndBenchmarkRows() throws {
        let unreadable = try XCTUnwrap(OverviewChanges.build(summaries: [try day(
            "2026-11-02", changes: FleetChangeSummary(
                computers: ComputerChanges(currentStamp: "20261102T060000",
                                           baselineStamp: "20261101T060000",
                                           baselineUnreadable: true),
                benchmarks: BenchmarkChanges(newlyFailing: 3)))], format: .standard))
        XCTAssertTrue(unreadable.computerRows.isEmpty)
        let rules = try XCTUnwrap(unreadable.benchmarkRow)
        XCTAssertEqual(rules.opens, .complianceBenchmarks)
        XCTAssertNil(rules.filter)
        XCTAssertEqual(OverviewChangesCard.navigation(for: rules),
                       ["tab": Tab.complianceBenchmarks.rawValue])
    }

    func testPatchRowsOpenOnlyWithTheComputersStamp() throws {
        var part = PatchChanges(
            currentStamp: "20261102T060000", baselineStamp: "20261026T060000",
            startedFailing: 2, stoppedFailing: 0)
        func rows() throws -> [OverviewChanges.Row] {
            try XCTUnwrap(OverviewChanges.build(
                summaries: [try day("2026-11-02", changes: FleetChangeSummary(patch: part))],
                format: .standard)).patchRows
        }
        XCTAssertTrue(try rows().allSatisfy { $0.filter == nil }, "a summary from before B2c")
        part.computersStamp = "20261102T050000"
        XCTAssertEqual(try rows().map { $0.filter?.kind }, [.patchStarted, nil])
    }

    // MARK: - Demo

    func testDemoFleetChangesAgreeWithTheDemoFleet() throws {
        let computers = try XCTUnwrap(DemoData.fleetChanges.computers)
        let (now, before) = (try XCTUnwrap(computers.currentCount),
                             try XCTUnwrap(computers.priorCount))
        XCTAssertEqual(now, DemoData.totalDevices)
        XCTAssertEqual(now - before, (computers.joined ?? 0) - (computers.left ?? 0))
        let gaps = DemoData.securityControls.total - DemoData.securityControls.fileVault
        XCTAssertLessThanOrEqual(computers.fileVaultOff ?? 0, gaps)
        XCTAssertTrue(computers.isValid)
        XCTAssertTrue(DemoData.overviewChanges.agents.isEmpty)
        let demoPatch = try XCTUnwrap(DemoData.fleetChanges.patch)
        XCTAssertLessThanOrEqual(demoPatch.startedFailing ?? 0, DemoData.patchFailures.count)
        XCTAssertTrue(demoPatch.isValid)
        XCTAssertEqual(DemoData.overviewChanges.patchRows.count, 2)
        for stamp in [computers.currentStamp, computers.baselineStamp, demoPatch.currentStamp,
                      demoPatch.baselineStamp] {
            let date = try XCTUnwrap(stamp.flatMap(PatchReleaseDateService.stampDate))
            XCTAssertLessThanOrEqual(date, DemoData.referenceDate, "no demo date after reference")
        }
        XCTAssertNil(DemoData.overviewChanges.patchScanDay, "the demo scan is the same day")
    }

    // MARK: - Mobile part

    private func mobileDay(
        _ date: String, _ mobile: MobileSummary?, changes: FleetChangeSummary? = nil
    ) -> DailySummary {
        DailySummary(
            date: date, totalDevices: 0, fileVaultPct: nil, compliancePct: nil, staleCount: nil,
            osCurrentPct: nil, crowdstrikePct: nil, patchPct: nil, mobile: mobile,
            changes: changes)
    }

    private func figures(
        managed: Int, stale: Int? = nil, staleDays: Int? = nil, jailbroken: Int? = nil,
        osCurrent: MobileSummary.Share? = nil, basis: String? = nil,
        platforms: [String: Int]? = nil
    ) -> MobileSummary {
        var mobile = MobileSummary(managed: managed, unmanaged: 0)
        mobile.stale = stale
        mobile.staleDays = staleDays
        mobile.jailbroken = jailbroken
        mobile.osCurrent = osCurrent
        mobile.osCurrentBasis = basis
        mobile.platforms = platforms?.mapValues { MobileSummary(managed: $0, unmanaged: 0) }
        return mobile
    }

    func testMobilePartComparesTheNewestTwoDaysWithMobileFigures() throws {
        let built = try XCTUnwrap(OverviewChanges.build(summaries: [
            mobileDay("2026-12-01", figures(managed: 99)),
            mobileDay("2026-12-03", figures(
                managed: 40, stale: 5, staleDays: 30, jailbroken: 0,
                osCurrent: .init(met: 84, of: 100), platforms: ["iOS": 10, "iPadOS": 30])),
            mobileDay("2026-12-05", nil),
            mobileDay("2026-12-08", figures(
                managed: 43, stale: 3, staleDays: 30, jailbroken: 0,
                osCurrent: .init(met: 81, of: 100),
                platforms: ["iOS": 10, "iPadOS": 32, "tvOS": 1])),
        ], format: .whole))
        XCTAssertEqual(built.day, "2026-12-08", "a mobile-only card takes the mobile part's day")
        XCTAssertNil(built.computers)
        let mobile = try XCTUnwrap(built.mobile)
        XCTAssertEqual([mobile.day, mobile.earlier], ["2026-12-08", "2026-12-03"],
                       "a day with no mobile figures is passed over")
        XCTAssertEqual(mobile.rows.map(\.label), [
            "Managed devices", "iPhones", "iPads", "Stale devices", "Jailbroken devices",
            "On current OS",
        ], "Apple TVs are on one day only, so that row is left out")
        XCTAssertEqual(mobile.rows.map(\.value), [
            "43 (3 more)", "No change",
            "32 (2 more)", "3 (2 fewer)",
            "No change", "84% → 81%",
        ])
        XCTAssertEqual(Set(mobile.rows.map(\.id)).count, mobile.rows.count)
        XCTAssertTrue(mobile.rows.allSatisfy { $0.id.hasPrefix("mobile.") },
                      "never the translated label")
        for row in mobile.rows { XCTAssertNil(OverviewChangesCard.navigation(for: row)) }
        XCTAssertNil(built.withoutMobile(), "nothing else is left")
    }

    func testMobileRowsSayNotMeasuredBeforeNotComparable() throws {
        let rows = { (older: MobileSummary, newer: MobileSummary) -> [String: String] in
            let part = try XCTUnwrap(MobileChanges.build(summaries: [
                self.mobileDay("2026-12-08", newer), self.mobileDay("2026-12-03", older),
            ], format: .whole))
            return Dictionary(uniqueKeysWithValues: part.rows.map { ($0.id, $0.value) })
        }
        let absent = try rows(
            figures(managed: 40, stale: 5, staleDays: 30),
            figures(managed: 40, staleDays: 14, osCurrent: .init(met: 1, of: 2), basis: "new"))
        XCTAssertEqual(absent["mobile.stale"], "Not measured", "absent wins over a changed rule")
        XCTAssertEqual(absent["mobile.osCurrent"], "Not measured")
        XCTAssertNil(absent["mobile.jailbroken"], "on neither day: not collected here, no row")
        let changedRule = try rows(
            figures(managed: 40, stale: 5, staleDays: 30, osCurrent: .init(met: 1, of: 2)),
            figures(managed: 40, stale: 9, staleDays: 14, osCurrent: .init(met: 1, of: 2),
                    basis: MobileSummary.perPlatformFeedBasis))
        XCTAssertEqual(changedRule["mobile.stale"], "Not comparable")
        XCTAssertEqual(changedRule["mobile.osCurrent"], "Not comparable")
        XCTAssertEqual(changedRule["mobile.managed"], "No change")
        XCTAssertEqual(
            MobileFinding.shareChangeText(
                current: 80.2, previous: 80.4, format: .whole),
            "No change", "the same printed share is no change")
        XCTAssertNil(MobileChanges.build(
            summaries: [mobileDay("2026-12-08", figures(managed: 40))], format: .whole),
            "one day is no comparison")
    }

    func testMacCardKeepsItsDayAndDropsOnlyTheMobilePart() throws {
        let built = try XCTUnwrap(OverviewChanges.build(summaries: [
            mobileDay("2026-12-03", figures(managed: 40), changes: counts),
            mobileDay("2026-12-08", figures(managed: 41)),
        ], format: .whole))
        XCTAssertEqual(built.day, "2026-12-03", "the Mac counts' day")
        XCTAssertEqual(built.mobile?.day, "2026-12-08")
        let macsOnly = try XCTUnwrap(built.withoutMobile())
        XCTAssertNil(macsOnly.mobile)
        XCTAssertEqual(macsOnly.computerRows, built.computerRows)
    }

    func testMobilePartStopsWhenMobileFiguresStopLanding() throws {
        let two = [mobileDay("2026-12-01", figures(managed: 40)),
                   mobileDay("2026-12-02", figures(managed: 41))]
        XCTAssertNotNil(MobileChanges.build(
            summaries: two + [mobileDay("2026-12-10", nil)], format: .whole),
            "eight days back is still shown, as a patch scan is")
        XCTAssertNil(MobileChanges.build(
            summaries: two + [mobileDay("2026-12-11", nil)], format: .whole))
    }

    /// Agent coverage alone never made a card; beside a mobile part it shows, and Present,
    /// which shows Macs only, still gets nothing.
    func testAgentRowsShowBesideAMobilePartWithNoMacPart() throws {
        func agentDay(_ date: String, _ share: Int, mobile: Int?) throws -> DailySummary {
            let figures = mobile.map { #","mobile":{"managed":\#($0),"unmanaged":0}"# } ?? ""
            return try SummaryJSONParser.decode(Data(
                (#"{"date":"\#(date)","totalDevices":10,"source":"jamf-cli","#
                    + #""securityAgentCoverage":{"Falcon":\#(share)}\#(figures)}"#).utf8))
        }
        XCTAssertNil(OverviewChanges.build(summaries: [
            try agentDay("2026-12-03", 40, mobile: nil),
            try agentDay("2026-12-08", 43, mobile: nil),
        ], format: .standard))
        let built = try XCTUnwrap(OverviewChanges.build(summaries: [
            try agentDay("2026-12-03", 40, mobile: 40),
            try agentDay("2026-12-08", 43, mobile: 41),
        ], format: .standard))
        XCTAssertNotNil(built.mobile)
        XCTAssertEqual(built.agents.map(\.label), ["Falcon"])
        XCTAssertNil(built.withoutMobile())
    }

    func testDemoCardsCarryAMobilePartWhereTheFleetHasMobileDevices() throws {
        let school = try XCTUnwrap(
            DemoData.overviewChanges(for: DemoData.schoolWorkspace, format: .whole))
        XCTAssertNil(school.computers, "the School summary records no Mac change")
        XCTAssertFalse(try XCTUnwrap(school.mobile).rows.isEmpty)
        let mixed = DemoData.cliProfiles.map(\.name).compactMap {
            DemoData.overviewChanges(for: $0, format: .whole)?.mobile
        }
        XCTAssertFalse(mixed.isEmpty, "a demo Jamf Pro workspace with mobile devices")
    }
}
