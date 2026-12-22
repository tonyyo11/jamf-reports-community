import XCTest
@testable import JamfReports

/// The Fleet Trend chart breaks a line where a workspace's figure was counted over other devices
/// than on its day before (`devices.exclude_unmanaged` turned on or off, or a day that could not
/// be counted). A figure that counts the whole fleet either way does not break on the switch, but
/// breaks on its own basis: the security score, and patch compliance where the group's drawn
/// days changed definition.
final class FleetTrendBoundaryTests: XCTestCase {

    private static let kept = RecordedFleetScope(
        macsKey: RecordedFleetScope.unmanagedOut, macsBase: "security", macsLeftOut: 5)
    private static let keptShareWholeFleet = RecordedFleetScope(
        macsKey: RecordedFleetScope.unmanagedOut, macsBase: "security",
        securityWholeFleet: true, macsLeftOut: 5)
    /// What the writer records for Macs it could not scope: no key, shares over the aggregate.
    private static let uncounted = RecordedFleetScope(macsKey: nil, securityWholeFleet: true)

    private func day(
        _ date: String, scope: RecordedFleetScope? = nil, fileVault: Double? = 50,
        devices: Int = 10, patchBasis: String? = nil, scoreBasis: String? = nil,
        patch: Double? = 50
    ) -> DailySummary {
        DailySummary(
            date: date, totalDevices: devices, fileVaultPct: fileVault, compliancePct: nil,
            staleCount: nil, osCurrentPct: 50, crowdstrikePct: nil, patchPct: patch,
            source: "jamf-cli", sipPct: 50, firewallPct: 50, gatekeeperPct: 50,
            securityScore: 50, patchPctBasis: patchBasis, securityScoreBasis: scoreBasis,
            fleetScope: scope)
    }

    private func date(_ text: String) throws -> Date {
        try XCTUnwrap(SummaryJSONParser.dateFormatter.date(from: text))
    }

    /// The chart's lines by label.
    private func series(
        _ members: [(profile: String, summaries: [DailySummary])]
    ) throws -> [String: ChartSeries] {
        let model = try XCTUnwrap(FleetWorkbookModel.build(
            groupName: "g", summariesByProfile: members, lookbackDays: 1, timestamp: "t"))
        return Dictionary(uniqueKeysWithValues: FleetWorkbookEmitter.trendSeries(model).map {
            ($0.label, $0)
        })
    }

    /// The chart's footnote reason: the sentence `FleetScope.changeReason` gives, English, with
    /// its full stop (the footnote drops it only where another clause follows).
    private func reason(from: String, to: String) -> String {
        let reason = Localization.english { FleetScope.changeReason(from: from, to: to) }
        XCTAssertTrue(reason.hasSuffix("."), reason)
        return reason
    }

    private let scopedLines = ["FileVault %", "SIP %", "Firewall %", "Gatekeeper %",
                               "OS Current %", "Security Score"]

    func testTurningTheSwitchOnBreaksEveryScopedLineOnThatDayAndNotPatch() throws {
        let lines = try series([("a", [day("2026-12-01"), day("2026-12-02", scope: Self.kept)])])
        for label in scopedLines {
            let line = try XCTUnwrap(lines[label], label)
            XCTAssertEqual(line.definitionChanges, [try date("2026-12-02")], label)
        }
        // The chart's footnote has a clause per broken day: the day's reasons ride on
        // the first line that breaks there.
        XCTAssertEqual(
            try XCTUnwrap(lines["FileVault %"]).definitionChangeReason,
            reason(from: "", to: RecordedFleetScope.unmanagedOut))
        XCTAssertEqual(lines.values.filter { $0.definitionChangeReason != nil }.count, 1)
        XCTAssertEqual(try XCTUnwrap(lines["Patch %"]).definitionChanges, [],
                       "patch counts the whole fleet either way")
    }

    func testTurningTheSwitchOffBreaksTheLineAgainWithTheOtherReason() throws {
        let lines = try series([("a", [
            day("2026-12-01", scope: Self.kept), day("2026-12-02", scope: Self.kept),
            day("2026-12-03")])])
        let line = try XCTUnwrap(lines["FileVault %"])
        XCTAssertEqual(line.definitionChanges, [try date("2026-12-03")])
        XCTAssertEqual(line.definitionChangeReason,
                       reason(from: RecordedFleetScope.unmanagedOut, to: ""))
    }

    func testOneWorkspacesFlipBreaksTheGroupLineOnlyOnItsOwnDay() throws {
        let lines = try series([
            ("a", [day("2026-12-01"), day("2026-12-02", scope: Self.kept),
                   day("2026-12-03", scope: Self.kept)]),
            ("b", [day("2026-12-01"), day("2026-12-02"), day("2026-12-03")]),
        ])
        XCTAssertEqual(try XCTUnwrap(lines["FileVault %"]).definitionChanges,
                       [try date("2026-12-02")])
    }

    /// The score line is the Mac figures' line for scope: a workspace's own flip breaks it on
    /// that workspace's day, whichever workspace comes first in the group.
    func testOneWorkspacesFlipBreaksTheScoreLineOnItsOwnDayWhicheverComesFirst() throws {
        let steady = [day("2026-12-01"), day("2026-12-02"), day("2026-12-03")]
        let flips = [day("2026-12-01"), day("2026-12-02", scope: Self.kept),
                     day("2026-12-03", scope: Self.kept)]
        for members in [[("a", steady), ("b", flips)], [("a", flips), ("b", steady)]] {
            let lines = try series(members)
            for label in ["FileVault %", "Security Score"] {
                XCTAssertEqual(try XCTUnwrap(lines[label]).definitionChanges,
                               [try date("2026-12-02")], label)
            }
        }
    }

    /// A workspace missing a day changes which workspace stands for the group on that day, not
    /// what the line counts: no workspace changed scope, so the score line stays joined.
    func testAMissingDayBreaksNeitherTheScoreLineNorTheMacLines() throws {
        let lines = try series([
            ("a", [day("2026-12-01"), day("2026-12-03")]),
            ("b", [day("2026-12-01", scope: Self.kept), day("2026-12-02", scope: Self.kept),
                   day("2026-12-03", scope: Self.kept)]),
        ])
        for label in ["FileVault %", "Security Score"] {
            XCTAssertEqual(try XCTUnwrap(lines[label]).definitionChanges, [], label)
        }
    }

    /// A workspace's scope flip on a day the score line has no point (its workspaces mix
    /// definitions) is not lost: it is on the next day the line draws, beside the definition's.
    func testAScopeFlipOnAGapDayBreaksTheScoreLineWhereItDrawsAgain() throws {
        let members = [
            ("a", [day("2026-12-01"), day("2026-12-02"), day("2026-12-03", scoreBasis: "x"),
                   day("2026-12-04", scoreBasis: "x")]),
            ("b", [day("2026-12-01"), day("2026-12-02"), day("2026-12-03", scope: Self.kept),
                   day("2026-12-04", scope: Self.kept, scoreBasis: "x")]),
        ]
        let model = try XCTUnwrap(FleetWorkbookModel.build(
            groupName: "g", summariesByProfile: members, lookbackDays: 1, timestamp: "t"))
        let found = model.definitionBreaks.filter { $0.metric == .securityScore }
        XCTAssertEqual(found.map(\.date), ["2026-12-04", "2026-12-04"])
        XCTAssertTrue(found.contains {
            $0.reason == reason(from: "", to: RecordedFleetScope.unmanagedOut)
        }, "the flip's own reason: \(found.map { $0.reason ?? "nil" })")
    }

    /// A day on which the workspaces score under different definitions has no point, and when the
    /// day ends with no workspace changing scope the first day drawn again is still marked where
    /// the definition on the line changed across it: once, on that day, never on the withheld one.
    func testAMixedDefinitionDayThatEndsOnANewDefinitionMarksTheFirstDayDrawnAgain() throws {
        let members = [
            ("a", [day("2026-12-01", scoreBasis: "x"), day("2026-12-02", scoreBasis: "x"),
                   day("2026-12-03", scoreBasis: "y")]),
            ("b", [day("2026-12-01", scoreBasis: "x"), day("2026-12-02", scoreBasis: "y"),
                   day("2026-12-03", scoreBasis: "y")]),
        ]
        let model = try XCTUnwrap(FleetWorkbookModel.build(
            groupName: "g", summariesByProfile: members, lookbackDays: 1, timestamp: "t"))
        XCTAssertEqual(
            model.definitionBreaks.filter { $0.metric == .securityScore }.map(\.date),
            ["2026-12-03"])
        let line = try XCTUnwrap(
            FleetWorkbookEmitter.trendSeries(model).first { $0.label == "Security Score" })
        XCTAssertEqual(line.definitionChanges, [try date("2026-12-03")],
                       "set up: the line carries the break, so the loop below has one to check")
        assertEveryBreakIsDrawn(model)
    }

    /// The same withheld day that ends on the definition the line had before it is not measured
    /// differently: no break, only the note that the score is not drawn on that day.
    func testAMixedDefinitionDayThatEndsOnTheSameDefinitionMarksNoBreak() throws {
        let members = [
            ("a", [day("2026-12-01", scoreBasis: "x"), day("2026-12-02", scoreBasis: "x"),
                   day("2026-12-03", scoreBasis: "x")]),
            ("b", [day("2026-12-01", scoreBasis: "x"), day("2026-12-02", scoreBasis: "y"),
                   day("2026-12-03", scoreBasis: "x")]),
        ]
        let model = try XCTUnwrap(FleetWorkbookModel.build(
            groupName: "g", summariesByProfile: members, lookbackDays: 1, timestamp: "t"))
        XCTAssertEqual(model.definitionBreaks.filter { $0.metric == .securityScore }, [])
        let note = try XCTUnwrap(FleetWorkbookEmitter.trendBreakNote(model))
        XCTAssertTrue(note.contains("Security Score is not drawn on Dec 2"), note)
        XCTAssertFalse(note.contains("Security Score measured differently"), note)
    }

    func testLinesStayJoinedWhereNoBasisChanged() throws {
        let scoped = [day("2026-12-01", scope: Self.kept), day("2026-12-02", scope: Self.kept)]
        let whole = [day("2026-12-01"), day("2026-12-02")]
        for members in [[("a", scoped), ("b", whole)], [("a", whole), ("b", whole)]] {
            let lines = try series(members)
            XCTAssertEqual(lines.count, 7, "every line is drawn, so the loop below checks them")
            for (label, line) in lines {
                XCTAssertEqual(line.definitionChanges, [], label)
                XCTAssertNil(line.definitionChangeReason, label)
            }
        }
    }

    /// Shares the rows could not recount are whole fleet on both sides of the flip: only the
    /// figures that count the Macs break.
    func testAWholeFleetShareDoesNotBreakAtTheFlipButTheMacFiguresDo() throws {
        let lines = try series([(
            "a", [day("2026-12-01"), day("2026-12-02", scope: Self.keptShareWholeFleet)])])
        for label in ["FileVault %", "SIP %", "Firewall %", "Gatekeeper %", "Security Score",
                      "Patch %"] {
            XCTAssertEqual(try XCTUnwrap(lines[label]).definitionChanges, [], label)
        }
        XCTAssertEqual(try XCTUnwrap(lines["OS Current %"]).definitionChanges,
                       [try date("2026-12-02")])
    }

    func testADayThatCouldNotBeCountedBreaksTheMacLineWithItsOwnReason() throws {
        let lines = try series([
            ("a", [day("2026-12-01"), day("2026-12-02", scope: Self.uncounted)])])
        let line = try XCTUnwrap(lines["OS Current %"])
        XCTAssertEqual(line.definitionChanges, [try date("2026-12-02")])
        XCTAssertEqual(line.definitionChangeReason,
                       reason(from: "", to: DailySummary.uncountedScope))
        XCTAssertEqual(try XCTUnwrap(lines["FileVault %"]).definitionChanges, [],
                       "the shares are over the aggregate on both days")
    }

    /// The break sits on a day the line has a point: a workspace's day with no figure is no
    /// "day before", and a break there would leave the flip joined.
    func testTheBreakLandsOnAChartedDayWhenTheDayBesideTheFlipHasNoFigure() throws {
        let lines = try series([("a", [
            day("2026-12-01"),
            day("2026-12-02", scope: Self.kept, fileVault: nil),
            day("2026-12-03", scope: Self.kept)])])
        let line = try XCTUnwrap(lines["FileVault %"])
        XCTAssertEqual(line.points.count, 2)
        XCTAssertEqual(line.definitionChanges, [try date("2026-12-03")])
    }

    /// A day whose weight is 0 (every Mac left out) has no point on the group line either.
    func testADayWithNoWeightIsNoDayBeforeAndCarriesNoBreak() throws {
        let lines = try series([("a", [
            day("2026-12-01"),
            day("2026-12-02", scope: Self.kept, devices: 0),
            day("2026-12-03", scope: Self.kept)])])
        let line = try XCTUnwrap(lines["FileVault %"])
        XCTAssertEqual(line.points.count, 2)
        XCTAssertEqual(line.definitionChanges, [try date("2026-12-03")])
    }

    // MARK: A workspace that stops counting while another still plots

    /// The group point changes from A and B to B alone on the day A leaves every Mac out, and
    /// back when A counts Macs again, so each of those days breaks the Mac lines; Patch, which
    /// weighs the aggregate A still has, does not.
    func testAWorkspaceThatStopsCountingBreaksTheGroupLineOnThatDayAndWhenItReturns() throws {
        let members = [
            ("a", [day("2026-12-01", scope: Self.kept),
                   day("2026-12-02", scope: Self.kept, devices: 0),
                   day("2026-12-03", scope: Self.kept, devices: 0),
                   day("2026-12-04", scope: Self.kept)]),
            ("b", [day("2026-12-01"), day("2026-12-02"), day("2026-12-03"), day("2026-12-04")]),
        ]
        let lines = try series(members)
        let fileVault = try XCTUnwrap(lines["FileVault %"])
        XCTAssertEqual(fileVault.points.count, 4, "B plots every day")
        XCTAssertEqual(fileVault.definitionChanges,
                       [try date("2026-12-02"), try date("2026-12-04")])
        let model = try XCTUnwrap(FleetWorkbookModel.build(
            groupName: "g", summariesByProfile: members, lookbackDays: 1, timestamp: "t"))
        let note = try XCTUnwrap(FleetWorkbookEmitter.trendBreakNote(model))
        XCTAssertTrue(note.contains("measured differently from Dec 2, 2026. "
            + "A workspace counts no devices in this figure from this day"), note)
        XCTAssertTrue(note.contains("Dec 4, 2026. A workspace counts devices in this figure "
            + "again from this day"), note)
        XCTAssertEqual(try XCTUnwrap(lines["Patch %"]).definitionChanges, [])
    }

    /// A workspace that records nothing on a day and counts no devices on the next is gone from
    /// the line from the first day: the break is on the day the line changes, not the day after.
    func testAWorkspaceThatStopsAfterAGapDayBreaksTheLineWhereItLosesTheWorkspace() throws {
        let members = [
            ("a", [day("2026-12-01", scope: Self.kept),
                   day("2026-12-03", scope: Self.kept, devices: 0)]),
            ("b", [day("2026-12-01"), day("2026-12-02"), day("2026-12-03")]),
        ]
        let model = try XCTUnwrap(FleetWorkbookModel.build(
            groupName: "g", summariesByProfile: members, lookbackDays: 1, timestamp: "t"))
        let line = try XCTUnwrap(
            FleetWorkbookEmitter.trendSeries(model).first { $0.label == "FileVault %" })
        XCTAssertEqual(line.points.count, 3)
        XCTAssertEqual(line.definitionChanges, [try date("2026-12-02")])
        let note = try XCTUnwrap(FleetWorkbookEmitter.trendBreakNote(model))
        XCTAssertTrue(note.contains("from Dec 2, 2026. A workspace counts no devices in this "
                                    + "figure from this day"), note)
        assertEveryBreakIsDrawn(model)
    }

    /// When no one else plots on the gap day the line first loses the workspace on the next day
    /// that has a point.
    func testAStopAfterAGapDayNobodyPlottedBreaksOnTheNextDayWithAPoint() throws {
        let members = [
            ("a", [day("2026-12-01", scope: Self.kept),
                   day("2026-12-03", scope: Self.kept, devices: 0)]),
            ("b", [day("2026-12-01"), day("2026-12-03"), day("2026-12-04")]),
        ]
        let model = try XCTUnwrap(FleetWorkbookModel.build(
            groupName: "g", summariesByProfile: members, lookbackDays: 1, timestamp: "t"))
        let line = try XCTUnwrap(
            FleetWorkbookEmitter.trendSeries(model).first { $0.label == "FileVault %" })
        XCTAssertEqual(line.definitionChanges, [try date("2026-12-03")])
        assertEveryBreakIsDrawn(model)
    }

    /// A workspace that comes back after a gap day joins the line on the day it has a point, with
    /// the line already drawn from the others on the gap day.
    func testAWorkspaceThatReturnsAfterAGapDayBreaksTheLineOnItsFirstDayBack() throws {
        let members = [
            ("a", [day("2026-12-01", scope: Self.kept, devices: 0),
                   day("2026-12-03", scope: Self.kept)]),
            ("b", [day("2026-12-02"), day("2026-12-03"), day("2026-12-04")]),
        ]
        let model = try XCTUnwrap(FleetWorkbookModel.build(
            groupName: "g", summariesByProfile: members, lookbackDays: 1, timestamp: "t"))
        let line = try XCTUnwrap(
            FleetWorkbookEmitter.trendSeries(model).first { $0.label == "FileVault %" })
        XCTAssertEqual(line.definitionChanges, [try date("2026-12-03")])
        assertEveryBreakIsDrawn(model)
    }

    /// With no other workspace the group has no point on the day A counts nothing, and the break
    /// the basis compare finds on the return is the only one.
    func testAWorkspaceThatStopsCountingAloneKeepsTheOneBreakOnItsReturn() throws {
        let lines = try series([("a", [
            day("2026-12-01"), day("2026-12-02", scope: Self.kept, devices: 0),
            day("2026-12-03", scope: Self.kept)])])
        let line = try XCTUnwrap(lines["FileVault %"])
        XCTAssertEqual(line.definitionChanges, [try date("2026-12-03")])
    }

    /// A workspace that was never scoped and loses its devices is a smaller fleet, not a change
    /// in what a figure counts.
    func testAnUnscopedWorkspaceThatEmptiesIsNotMarked() throws {
        let lines = try series([
            ("a", [day("2026-12-01"), day("2026-12-02", devices: 0), day("2026-12-03")]),
            ("b", [day("2026-12-01"), day("2026-12-02"), day("2026-12-03")]),
        ])
        for label in scopedLines {
            XCTAssertEqual(try XCTUnwrap(lines[label]).definitionChanges, [], label)
        }
    }

    /// A workspace with no figure for the line never had a point to lose, so its device count
    /// going to 0 and back changes nothing on the group line and marks nothing.
    func testAWorkspaceWithNoFigureForTheLineIsNotMarkedWhenItsDeviceCountFlips() throws {
        let lines = try series([
            ("a", [day("2026-12-01", scope: Self.kept, fileVault: nil),
                   day("2026-12-02", scope: Self.kept, fileVault: nil, devices: 0),
                   day("2026-12-03", scope: Self.kept, fileVault: nil)]),
            ("b", [day("2026-12-01"), day("2026-12-02"), day("2026-12-03")]),
        ])
        XCTAssertEqual(try XCTUnwrap(lines["FileVault %"]).definitionChanges, [])
    }

    /// The day a workspace counts Macs again is also the day its own basis changed: that day has
    /// the one break, with the basis reason, not a second one for the count.
    func testAReturnThatIsAlsoABasisFlipHasOneBreakWithTheBasisReason() throws {
        let members = [
            ("a", [day("2026-12-01"), day("2026-12-02", scope: Self.kept, devices: 0),
                   day("2026-12-03", scope: Self.kept)]),
            ("b", [day("2026-12-01"), day("2026-12-02"), day("2026-12-03")]),
        ]
        let model = try XCTUnwrap(FleetWorkbookModel.build(
            groupName: "g", summariesByProfile: members, lookbackDays: 1, timestamp: "t"))
        let found = model.definitionBreaks.filter { $0.metric == .fileVault }
            .sorted { $0.date < $1.date }
        XCTAssertEqual(found.map(\.date), ["2026-12-02", "2026-12-03"])
        let first = found[0].reason ?? "", second = found[1].reason ?? ""
        XCTAssertTrue(first.contains("counts no devices"), first)
        XCTAssertFalse(second.contains("counts devices in this figure again"), second)
    }

    // MARK: Breaks that are not a scope change

    /// The breaks come from the calculator the Trends screen and the Charts sheet use, so a
    /// basis change a workspace records breaks its line here too, with or without the switch.
    func testAPatchBasisChangeBreaksThePatchLineAndSaysWhy() throws {
        let lines = try series([("a", [
            day("2026-12-01"),
            day("2026-12-02", patchBasis: DailySummary.deviceWeightedPatchBasis)])])
        let patch = try XCTUnwrap(lines["Patch %"])
        XCTAssertEqual(patch.definitionChanges, [try date("2026-12-02")])
        let reason = try XCTUnwrap(patch.definitionChangeReason)
        XCTAssertTrue(reason.hasPrefix("Patch compliance is now weighted by device"), reason)
        XCTAssertTrue(reason.hasSuffix("."), reason)
        for label in scopedLines {
            XCTAssertEqual(try XCTUnwrap(lines[label]).definitionChanges, [], label)
        }
    }

    /// The score's break says what changed, since the Trends screen's own note is not on this
    /// sheet or its picture.
    func testASecurityScoreBasisChangeBreaksTheScoreLineAndSaysWhy() throws {
        let members = [("a", [day("2026-12-01", scoreBasis: "fileVault"),
                              day("2026-12-02", scoreBasis: "fileVault,sip")])]
        let lines = try series(members)
        let score = try XCTUnwrap(lines["Security Score"])
        XCTAssertEqual(score.definitionChanges, [try date("2026-12-02")])
        let reason = try XCTUnwrap(score.definitionChangeReason)
        XCTAssertTrue(reason.hasPrefix("Its factors or their weights changed"), reason)
        XCTAssertEqual(try XCTUnwrap(lines["FileVault %"]).definitionChanges, [])
        let model = try XCTUnwrap(FleetWorkbookModel.build(
            groupName: "g", summariesByProfile: members, lookbackDays: 1, timestamp: "t"))
        XCTAssertEqual(FleetWorkbookEmitter.trendBreakNote(model),
                       "Security Score measured differently from Dec 2, 2026. \(reason)")
    }

    /// A default-config upgrader's score steps because Checked in counts Macs by another rule,
    /// not because a factor or weight changed, and the footnote says that.
    func testAnUpgradersScoreBreakNamesTheCheckedInRuleNotTheFactors() throws {
        let upgraded = SecurityScoreFactor.basis(SecurityScoreFactor.nativeDefaults)
        let older = SecurityScoreFactor.withoutDefinitionMarks(upgraded)
        let lines = try series([("a", [day("2026-12-01", scoreBasis: older),
                                       day("2026-12-02", scoreBasis: upgraded)])])
        let reason = try XCTUnwrap(try XCTUnwrap(lines["Security Score"]).definitionChangeReason)
        XCTAssertTrue(reason.hasPrefix("\"Checked in\" now leaves out Macs"), reason)
        XCTAssertFalse(reason.contains("Config › Scoring"), reason)
    }

    // MARK: What the reader sees of a break

    /// The flip of a workspace the group's lines break on: six lines break the same day.
    private func flipped() throws -> FleetWorkbookModel {
        try XCTUnwrap(FleetWorkbookModel.build(
            groupName: "g",
            summariesByProfile: [("a", [day("2026-12-01"), day("2026-12-02", scope: Self.kept)])],
            lookbackDays: 1, timestamp: "t"))
    }

    private static let flipReason =
        "Unmanaged devices are left out from this day. Before, every device counted, and those "
        + "days could not be counted again."

    /// Six lines break on the one day, so the footnote has one clause that names two and counts
    /// the other four, with the reason after it: it is one short clause, and no ".;"
    /// joins two clauses (review of the Fleet Trend footnote).
    func testTheFootnoteIsOneClauseForTheSixLinesThatBreakTogether() throws {
        let series = FleetWorkbookEmitter.trendSeries(try flipped())
        XCTAssertEqual(series.filter { !$0.definitionChanges.isEmpty }.count, 6)
        let note = try XCTUnwrap(
            ChartRenderer.definitionChangeNote(series, calendar: ChartRenderer.chartCalendar()))
        XCTAssertEqual(
            note, "FileVault %, SIP % and 4 more measured differently from Dec 2, 2026: "
                + Self.flipReason)
        XCTAssertFalse(note.contains(".;"), note)
    }

    /// The same sentence is the picture's alt text and a cell under the table, so a reader of the
    /// cells learns the lines broke, and no line is cut from it as the footnote cuts what runs
    /// past its third row.
    func testTheBreakIsInTheAltTextAndInACellUnderTheTable() throws {
        let model = try flipped()
        let sentence = "FileVault %, SIP %, Firewall %, Gatekeeper %, OS Current %, Security Score "
            + "measured differently from Dec 2, 2026. \(Self.flipReason)"
        XCTAssertEqual(FleetWorkbookEmitter.trendBreakNote(model), sentence)
        let workbook = FleetWorkbookEmitter.workbook(for: model)
        let sheet = try XCTUnwrap(workbook.sheet(named: "Fleet Trend"))
        let cells = sheet.cells.compactMap { cell -> (Int, String)? in
            if case .string(let text) = cell.value { return (cell.row, text) }
            return nil
        }
        let row = try XCTUnwrap(cells.first { $0.1 == "Note: " + sentence }?.0, "\(cells)")
        XCTAssertGreaterThan(row, model.trend.count, "under the table")
        let image = try XCTUnwrap(sheet.imageEmbeds.first)
        XCTAssertGreaterThan(image.row, row, "the note is not under the picture")
        XCTAssertEqual(image.description,
                       "Line chart of fleet security controls over time. \(sentence)")
    }

    func testNoBreakMeansNoNoteAndTheFixedAltText() throws {
        let model = try XCTUnwrap(FleetWorkbookModel.build(
            groupName: "g",
            summariesByProfile: [("a", [day("2026-12-01"), day("2026-12-02"), day("2026-12-03")])],
            lookbackDays: 1, timestamp: "t"))
        XCTAssertNil(FleetWorkbookEmitter.trendBreakNote(model))
        let workbook = FleetWorkbookEmitter.workbook(for: model)
        let sheet = try XCTUnwrap(workbook.sheet(named: "Fleet Trend"))
        XCTAssertEqual(sheet.imageEmbeds.first?.description,
                       "Line chart of fleet security controls over time.")
    }

    /// The reason is report text, so it stays English whatever the app's language. Under test
    /// the catalog is absent, so only the pseudo-localization marks a wrapper that is missing,
    /// and the model is built inside it: the reason is made there.
    func testTheReasonStaysEnglishUnderPseudoLocalization() throws {
        try Localization.$isPseudo.withValue(true) {
            XCTAssertTrue(FleetScope.changeReason(from: "", to: RecordedFleetScope.unmanagedOut)
                .contains("\u{27E6}"), "the control: unwrapped text is marked")
            let model = try flipped()
            let made = model.definitionBreaks.compactMap(\.reason)
            XCTAssertFalse(made.isEmpty)
            XCTAssertFalse(made.joined().contains("\u{27E6}"), "\(made)")
            let reasons = FleetWorkbookEmitter.trendSeries(model)
                .compactMap(\.definitionChangeReason)
            XCTAssertEqual(reasons.count, 1)
            XCTAssertFalse(reasons.joined().contains("\u{27E6}"), "\(reasons)")
            let sentence = FleetWorkbookEmitter.trendBreakNote(model) ?? ""
            XCTAssertFalse(sentence.isEmpty)
            XCTAssertFalse(sentence.contains("\u{27E6}"), sentence)
        }
    }

    // MARK: A break on a day the group line has no point for

    /// Every break is on a day its line is drawn and none on the line's first drawn day, which
    /// has no day before it to differ from.
    private func assertEveryBreakIsDrawn(
        _ model: FleetWorkbookModel, file: StaticString = #filePath, line: UInt = #line
    ) {
        for series in FleetWorkbookEmitter.trendSeries(model) {
            let drawn = series.points.map(\.date).sorted()
            for change in series.definitionChanges {
                XCTAssertTrue(drawn.contains(change), "\(series.label) \(change)",
                              file: file, line: line)
                XCTAssertNotEqual(change, drawn.first, series.label, file: file, line: line)
            }
        }
    }

    /// Patch has no group point on a day whose workspaces mix definitions, so a workspace's own
    /// switch to the device-weighted figure on that day breaks a line that is not drawn there.
    /// The line breaks on the next day it draws on the new definition.
    func testAPatchBreakOnADayWithNoGroupPointFallsOnTheNextDayOfTheNewDefinition() throws {
        let device = DailySummary.deviceWeightedPatchBasis
        let members = [
            ("a", [day("2026-12-01"), day("2026-12-02", patchBasis: device),
                   day("2026-12-03", patchBasis: device)]),
            ("b", [day("2026-12-02")]),
        ]
        let model = try XCTUnwrap(FleetWorkbookModel.build(
            groupName: "g", summariesByProfile: members, lookbackDays: 1, timestamp: "t"))
        let patch = try XCTUnwrap(
            FleetWorkbookEmitter.trendSeries(model).first { $0.label == "Patch %" })
        XCTAssertEqual(patch.points.map(\.date), [try date("2026-12-01"), try date("2026-12-03")],
                       "no point on the mixed day")
        XCTAssertEqual(patch.definitionChanges, [try date("2026-12-03")])
        XCTAssertTrue(try XCTUnwrap(FleetWorkbookEmitter.trendBreakNote(model))
            .hasPrefix("Patch % measured differently from Dec 3, 2026."))
        assertEveryBreakIsDrawn(model)
    }

    /// A switches on the 2nd and has no file on the 3rd; B stays on the old figure through the
    /// 3rd. The 2nd mixes the two, so it has no point, and the 3rd is B alone on the old
    /// definition: the break is on the 4th, where A alone first draws the new one. Moved to the
    /// next drawn day instead, it landed on the 3rd and the 4th joined across the definitions.
    func testAPatchBreakNeverLandsOnADayThatStillDrawsTheOldDefinition() throws {
        let device = DailySummary.deviceWeightedPatchBasis
        let members = [
            ("a", [day("2026-12-01"), day("2026-12-02", patchBasis: device),
                   day("2026-12-04", patchBasis: device)]),
            ("b", [day("2026-12-01"), day("2026-12-02"), day("2026-12-03")]),
        ]
        let model = try XCTUnwrap(FleetWorkbookModel.build(
            groupName: "g", summariesByProfile: members, lookbackDays: 1, timestamp: "t"))
        let patch = try XCTUnwrap(
            FleetWorkbookEmitter.trendSeries(model).first { $0.label == "Patch %" })
        XCTAssertEqual(
            patch.points.map(\.date),
            [try date("2026-12-01"), try date("2026-12-03"), try date("2026-12-04")])
        XCTAssertEqual(patch.definitionChanges, [try date("2026-12-04")])
        let reason = try XCTUnwrap(patch.definitionChangeReason)
        XCTAssertTrue(reason.hasPrefix("Patch compliance is now weighted by device"), reason)
        XCTAssertTrue(try XCTUnwrap(FleetWorkbookEmitter.trendBreakNote(model))
            .hasPrefix("Patch % measured differently from Dec 4, 2026."))
        assertEveryBreakIsDrawn(model)
    }

    /// One of three workspaces switching never gives the group a point on the new figure while
    /// the other two stay on the old one, and the line breaks only once all agree again.
    func testOneOfThreeWorkspacesSwitchingBreaksWhenTheGroupDrawsTheNewFigure() throws {
        let device = DailySummary.deviceWeightedPatchBasis
        let members = [
            ("a", [day("2026-12-01"), day("2026-12-02", patchBasis: device),
                   day("2026-12-03", patchBasis: device)]),
            ("b", [day("2026-12-01"), day("2026-12-02"), day("2026-12-03", patchBasis: device)]),
            ("c", [day("2026-12-01"), day("2026-12-02"), day("2026-12-03", patchBasis: device)]),
        ]
        let model = try XCTUnwrap(FleetWorkbookModel.build(
            groupName: "g", summariesByProfile: members, lookbackDays: 1, timestamp: "t"))
        let patch = try XCTUnwrap(
            FleetWorkbookEmitter.trendSeries(model).first { $0.label == "Patch %" })
        XCTAssertEqual(patch.points.map(\.date), [try date("2026-12-01"), try date("2026-12-03")])
        XCTAssertEqual(patch.definitionChanges, [try date("2026-12-03")])
        assertEveryBreakIsDrawn(model)
    }

    /// Two workspaces give the same line two different reasons on the same day, a scope flip
    /// and a workspace that counts no devices: the line carries both, the footnote says each
    /// once, and nothing joins to ".;".
    func testTwoReasonsOnOneDayAreBothInTheFootnote() throws {
        let members = [
            ("a", [day("2026-12-01"), day("2026-12-02", scope: Self.kept)]),
            ("b", [day("2026-12-01", scope: Self.kept),
                   day("2026-12-02", scope: Self.kept, devices: 0)]),
        ]
        let model = try XCTUnwrap(FleetWorkbookModel.build(
            groupName: "g", summariesByProfile: members, lookbackDays: 1, timestamp: "t"))
        let series = FleetWorkbookEmitter.trendSeries(model)
        let fileVault = try XCTUnwrap(series.first { $0.label == "FileVault %" })
        XCTAssertEqual(fileVault.definitionChanges, [try date("2026-12-02")])
        let stops = "A workspace counts no devices in this figure from this day, so it covers "
            + "the other workspaces only."
        XCTAssertEqual(fileVault.definitionChangeReason, "\(Self.flipReason) \(stops)")
        let note = try XCTUnwrap(
            ChartRenderer.definitionChangeNote(series, calendar: ChartRenderer.chartCalendar()))
        XCTAssertEqual(
            note, "FileVault %, SIP % and 4 more measured differently from Dec 2, 2026: "
                + "\(Self.flipReason) \(stops)")
        XCTAssertFalse(note.contains(".;"), note)
        assertEveryBreakIsDrawn(model)
    }

    /// Lines that break on one day for different reasons: FileVault's has a second one (a
    /// workspace has no FileVault figure that day) and the others' has the scope flip alone.
    /// The footnote names the day once and each sentence once, not "flip stops flip".
    func testLinesWithOverlappingReasonsOnOneDayDoNotRepeatASentence() throws {
        let members = [
            ("a", [day("2026-12-01"), day("2026-12-02", scope: Self.kept)]),
            ("b", [day("2026-12-01", scope: Self.kept),
                   day("2026-12-02", scope: Self.kept, fileVault: nil)]),
        ]
        let model = try XCTUnwrap(FleetWorkbookModel.build(
            groupName: "g", summariesByProfile: members, lookbackDays: 1, timestamp: "t"))
        let series = FleetWorkbookEmitter.trendSeries(model)
        let stops = "A workspace counts no devices in this figure from this day, so it covers "
            + "the other workspaces only."
        let note = try XCTUnwrap(
            ChartRenderer.definitionChangeNote(series, calendar: ChartRenderer.chartCalendar()))
        XCTAssertEqual(
            note, "FileVault %, SIP % and 4 more measured differently from Dec 2, 2026: "
                + "\(Self.flipReason) \(stops)")
        XCTAssertEqual(note.components(separatedBy: Self.flipReason).count, 2, note)
        assertEveryBreakIsDrawn(model)
    }

    /// A scoped workspace whose patch figure appears on a day whose workspaces mix definitions
    /// would "count again" on a day the group line has no point; no break is drawn there.
    func testAPatchFigureThatAppearsOnAMixedDayMarksNoDayWithNoPoint() throws {
        let device = DailySummary.deviceWeightedPatchBasis
        let members = [
            ("a", [day("2026-12-01"), day("2026-12-02")]),
            ("b", [day("2026-12-01", scope: Self.kept, patch: nil),
                   day("2026-12-02", scope: Self.kept, patchBasis: device)]),
        ]
        let model = try XCTUnwrap(FleetWorkbookModel.build(
            groupName: "g", summariesByProfile: members, lookbackDays: 1, timestamp: "t"))
        XCTAssertEqual(model.definitionBreaks.filter { $0.metric == .patch }, [])
        let patch = try XCTUnwrap(
            FleetWorkbookEmitter.trendSeries(model).first { $0.label == "Patch %" })
        XCTAssertEqual(patch.points.map(\.date), [try date("2026-12-01")],
                       "no point on the day that mixes the two definitions")
        XCTAssertEqual(patch.definitionChanges, [])
        assertEveryBreakIsDrawn(model)
    }

    /// A workspace that records a different definition on the group's last drawn day has no
    /// later day to break, so nothing is marked there.
    func testABreakAfterTheLastDrawnDayIsDropped() throws {
        let device = DailySummary.deviceWeightedPatchBasis
        let members = [
            ("a", [day("2026-12-01"), day("2026-12-02")]),
            ("b", [day("2026-12-01"), day("2026-12-02", patchBasis: device)]),
        ]
        let model = try XCTUnwrap(FleetWorkbookModel.build(
            groupName: "g", summariesByProfile: members, lookbackDays: 1, timestamp: "t"))
        let patch = try XCTUnwrap(
            FleetWorkbookEmitter.trendSeries(model).first { $0.label == "Patch %" })
        XCTAssertEqual(patch.points.map(\.date), [try date("2026-12-01")])
        XCTAssertEqual(patch.definitionChanges, [])
        // The day with no point is named as a gap; no break sentence marks it.
        let note = try XCTUnwrap(FleetWorkbookEmitter.trendBreakNote(model))
        XCTAssertEqual(note, FleetWorkbookEmitter.patchGapNote(model))
        XCTAssertTrue(note.hasPrefix("Patch compliance is not drawn on Dec 2:"), note)
        XCTAssertFalse(note.contains("measured differently from"), note)
    }

    /// Days 1 and 2 mix score definitions, so the group line has no point, and a scoped
    /// workspace flips on day 2. Every workspace agrees from day 3, the line's first drawn day:
    /// a flip carried there would mark a break with nothing on its left to differ from.
    func testAScopeFlipBeforeTheScoreLinesFirstDrawnDayMarksNoBreak() throws {
        let members = [
            ("a", [day("2026-12-01", scoreBasis: "x"), day("2026-12-02", scoreBasis: "x"),
                   day("2026-12-03", scoreBasis: "x")]),
            ("b", [day("2026-12-01"), day("2026-12-02", scope: Self.kept),
                   day("2026-12-03", scope: Self.kept, scoreBasis: "x")]),
        ]
        let model = try XCTUnwrap(FleetWorkbookModel.build(
            groupName: "g", summariesByProfile: members, lookbackDays: 1, timestamp: "t"))
        let score = try XCTUnwrap(
            FleetWorkbookEmitter.trendSeries(model).first { $0.label == "Security Score" })
        XCTAssertEqual(score.points.map(\.date), [try date("2026-12-03")], "drawn from day 3")
        XCTAssertEqual(score.definitionChanges, [])
        XCTAssertEqual(model.definitionBreaks.filter { $0.metric == .securityScore }, [])
        // The Mac lines flip on day 2 and break there; the score line has no break to name.
        let note = try XCTUnwrap(FleetWorkbookEmitter.trendBreakNote(model))
        XCTAssertFalse(note.contains("Security Score measured differently"), note)
        XCTAssertTrue(note.contains("Security Score is not drawn on Dec 1 and Dec 2"), note)
        assertEveryBreakIsDrawn(model)
    }

    /// The same flip on the line's own first drawn day: the day before is a day with no point, so
    /// there is nothing on the line to differ from, and no break is marked there either.
    func testAScopeFlipOnTheScoreLinesFirstDrawnDayMarksNoBreak() throws {
        let members = [
            ("a", [day("2026-12-01", scoreBasis: "x"), day("2026-12-02", scoreBasis: "x"),
                   day("2026-12-03", scoreBasis: "x")]),
            ("b", [day("2026-12-01"), day("2026-12-02", scope: Self.kept, scoreBasis: "x"),
                   day("2026-12-03", scope: Self.kept, scoreBasis: "x")]),
        ]
        let model = try XCTUnwrap(FleetWorkbookModel.build(
            groupName: "g", summariesByProfile: members, lookbackDays: 1, timestamp: "t"))
        let score = try XCTUnwrap(
            FleetWorkbookEmitter.trendSeries(model).first { $0.label == "Security Score" })
        XCTAssertEqual(
            score.points.map(\.date), [try date("2026-12-02"), try date("2026-12-03")],
            "drawn from day 2")
        XCTAssertEqual(score.definitionChanges, [])
        XCTAssertEqual(model.definitionBreaks.filter { $0.metric == .securityScore }, [])
        assertEveryBreakIsDrawn(model)
    }
}
