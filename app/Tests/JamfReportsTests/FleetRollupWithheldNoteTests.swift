import XCTest
@testable import JamfReports

/// The fleet rollup shows no Previous or change for a figure whose two days were not counted the
/// same way, and the reader of the fleet CSV or the Fleet Summary sheet is told why in a note.
/// Before, only a group that mixed marked and unmarked workspaces got one (`mixedScope`), so a
/// group whose every workspace flipped together showed dashes with no reason. These tests read
/// the CSV text and the sheet cells, not the rollup model.
final class FleetRollupWithheldNoteTests: XCTestCase {

    private static let kept = RecordedFleetScope(
        macsKey: RecordedFleetScope.unmanagedOut, macsBase: "security", macsLeftOut: 5)
    private static let unknown = RecordedFleetScope(key: nil)
    /// Macs left out, shares still over the aggregate: only the Mac figures change population.
    private static let sharesWhole = RecordedFleetScope(
        macsKey: RecordedFleetScope.unmanagedOut, macsBase: "security",
        securityWholeFleet: true, macsLeftOut: 5)
    /// The Macs could not be scoped, shares over the aggregate: only the Mac figures are unknown.
    private static let macsUncounted = RecordedFleetScope(macsKey: nil, securityWholeFleet: true)

    /// What a scope withhold says it took, by which family of rows did not compare.
    private static let bothRows = "the figures that count devices"
    private static let macRows = "Macs, Stale Macs and OS Current %"
    private static let shareRows = "the security shares and the security score"

    private static func scopeChanged(_ rows: String = bothRows) -> String {
        "Unmanaged devices were left out on one of the two days compared and counted on the "
            + "other in at least one workspace, so \(rows) show no previous value or change."
    }
    private static func scopeUnknown(_ rows: String = bothRows) -> String {
        "The devices counted on one of the two days compared could not be established in at "
            + "least one workspace (that day could not tell which devices were unmanaged), so "
            + "\(rows) show no previous value or change."
    }
    private static let staleRule =
        "The stale rule changed between the two days compared in at least one workspace, so "
        + "Stale Macs shows no previous value or change."
    private static let patch =
        "Patch compliance was recorded under different definitions across the workspaces or "
        + "days compared (device-weighted from 2.9), so it shows no previous value or change."
    private static let score =
        "The security score was recorded under different definitions across the workspaces or "
        + "days compared (its factors or their weights changed), so it shows no previous value "
        + "or change."

    /// The group's current score is absent where today's workspaces were scored differently.
    private static let scoreGroup =
        "The security score is not shown for the group: its workspaces are scored on different "
        + "factors or weights."

    private static let scoreMark =
        "The security score counted \"Checked in\" two ways across the workspaces or days "
        + "compared (Macs with no usable date, a date in the future or no Jamf binary were "
        + "counted at one end and left out at the other), so it shows no previous value or change."

    /// The three families a scope withhold names, one per way the two figure sets can differ.
    func testTheRowsAScopeWithholdNamesFollowWhichSetDidNotCompare() {
        XCTAssertEqual(
            FleetRollup.scopeRows(macsComparable: false, securityComparable: false),
            Self.bothRows)
        XCTAssertEqual(
            FleetRollup.scopeRows(macsComparable: false, securityComparable: true),
            Self.macRows)
        XCTAssertEqual(
            FleetRollup.scopeRows(macsComparable: true, securityComparable: false),
            Self.shareRows, "the default arm: the Macs compare, the security figures do not")
    }

    /// A default-config upgrader's two bases: the same native factors, one written with the
    /// `checked_in@2` mark, built by the writer and its mark stripper.
    private static let upgradedBasis = SecurityScoreFactor.basis(SecurityScoreFactor.nativeDefaults)
    private static let olderBasis = SecurityScoreFactor.withoutDefinitionMarks(upgradedBasis)

    private func day(
        _ date: String, scope: RecordedFleetScope? = nil, devices: Int = 10,
        patchBasis: String? = nil, scoreBasis: String? = nil, staleDays: Int? = nil
    ) -> DailySummary {
        DailySummary(
            date: date, totalDevices: devices, fileVaultPct: 80, compliancePct: nil,
            staleCount: staleDays.map { _ in 2 }, osCurrentPct: 50, crowdstrikePct: nil,
            patchPct: 70, source: "jamf-cli", sipPct: 80, firewallPct: 80, gatekeeperPct: 80,
            securityScore: 60, patchPctBasis: patchBasis, securityScoreBasis: scoreBasis,
            staleRule: staleDays.map { RecordedStaleRule(StaleRule(days: $0)) },
            fleetScope: scope)
    }

    /// Two workspaces, each with the same two days built by `make`.
    private func members(
        _ make: (String) -> [DailySummary]
    ) -> [(profile: String, summaries: [DailySummary])] {
        [("a", make("a")), ("b", make("b"))]
    }

    /// The CSV the group report writes, and the Fleet Summary sheet of its workbook.
    private func outputs(
        _ members: [(profile: String, summaries: [DailySummary])]
    ) throws -> (csv: [String], sheet: [String]) {
        let group = ReportGroup(name: "g", workspaces: members.map(\.profile))
        let rollup = try XCTUnwrap(FleetReportEmitter.rollup(
            for: group, summariesByProfile: members.map(\.summaries), lookbackDays: 1))
        let model = try XCTUnwrap(FleetWorkbookModel.build(
            groupName: "g", summariesByProfile: members, lookbackDays: 1, timestamp: "t"))
        let sheet = try XCTUnwrap(
            FleetWorkbookEmitter.workbook(for: model).sheet(named: "Fleet Summary"))
        let cells = sheet.cells.compactMap { cell -> String? in
            if case .string(let text) = cell.value { return text }
            return nil
        }
        return (FleetReportEmitter.csv(for: rollup).split(separator: "\n").map(String.init), cells)
    }

    /// Whether the CSV row for `label` has a Previous (its last two fields are not both dashes).
    private func keepsItsPrevious(_ label: String, _ csv: [String]) -> Bool {
        csv.contains { $0.hasPrefix(label + ",") && !$0.hasSuffix(",—,—") }
    }

    /// The text after "Note: " of every note line (a CSV field with a comma or a quote is
    /// quoted, its own quotes doubled).
    private func notes(_ lines: [String]) -> [String] {
        lines.compactMap { line in
            let text = line.hasPrefix("\"")
                ? String(line.dropFirst().dropLast()).replacingOccurrences(of: "\"\"", with: "\"")
                : line
            return text.hasPrefix("Note: ") ? String(text.dropFirst(6)) : nil
        }
    }

    // MARK: A flip no workspace escaped

    func testAGroupWhoseEveryWorkspaceFlippedSaysWhyThereIsNoPrevious() throws {
        let both = members { _ in [day("2026-12-01"), day("2026-12-02", scope: Self.kept)] }
        let out = try outputs(both)
        XCTAssertEqual(notes(out.csv), [Self.scopeChanged()])
        XCTAssertEqual(notes(out.sheet), [Self.scopeChanged()])
        XCTAssertTrue(out.csv.contains("Macs,20,—,—"), "\(out.csv)")
    }

    func testADayThatCouldNotBeCountedSaysSoInstead() throws {
        let both = members { _ in [day("2026-12-01"), day("2026-12-02", scope: Self.unknown)] }
        let out = try outputs(both)
        XCTAssertEqual(notes(out.csv), [Self.scopeUnknown()])
        XCTAssertEqual(notes(out.sheet), [Self.scopeUnknown()])
    }

    // MARK: A scope change that took one family of rows

    /// The shares are over the aggregate on both days, so only the Mac figures lost a Previous:
    /// the note names them and not the shares, which keep theirs.
    func testAFlipThatLeftTheSharesAloneNamesOnlyTheMacRows() throws {
        let out = try outputs([
            ("a", [day("2026-12-01"), day("2026-12-02", scope: Self.sharesWhole)]),
        ])
        XCTAssertEqual(notes(out.csv).filter { !$0.hasPrefix("mixed") },
                       [Self.scopeChanged(Self.macRows)])
        XCTAssertTrue(out.csv.contains("Macs,10,—,—"), "\(out.csv)")
        XCTAssertTrue(keepsItsPrevious("FileVault %", out.csv))
    }

    /// A day the writer could not scope has the shares over the aggregate too, so the shares keep
    /// their Previous against a whole-fleet day and the unknown note names the Mac rows only.
    func testAnUncountedDayNamesOnlyTheMacRows() throws {
        let out = try outputs([
            ("a", [day("2026-12-01"), day("2026-12-02", scope: Self.macsUncounted)]),
        ])
        XCTAssertEqual(notes(out.csv).filter { !$0.hasPrefix("scope unknown") },
                       [Self.scopeUnknown(Self.macRows)])
        XCTAssertTrue(keepsItsPrevious("FileVault %", out.csv))
    }

    /// The shares moved from the kept Macs to the aggregate while the Macs stayed out: the Mac
    /// figures keep their Previous and the note names the shares alone.
    func testAChangeThatTookOnlyTheSharesNamesOnlyTheShareRows() throws {
        let out = try outputs([
            ("a", [day("2026-12-01", scope: Self.kept),
                   day("2026-12-02", scope: Self.sharesWhole)]),
        ])
        XCTAssertEqual(notes(out.csv).filter { !$0.hasPrefix("mixed") },
                       [Self.scopeChanged(Self.shareRows)])
        XCTAssertEqual(notes(out.sheet).filter { !$0.hasPrefix("mixed") },
                       [Self.scopeChanged(Self.shareRows)])
        XCTAssertTrue(keepsItsPrevious("Macs", out.csv), "\(out.csv)")
        XCTAssertFalse(keepsItsPrevious("FileVault %", out.csv), "\(out.csv)")
    }

    /// Two workspaces, two causes, two reaches: the Macs of one could not be counted and the
    /// shares of the other changed population. Each note names only the rows its own cause took,
    /// not the union (CodeRabbit review of the rollup's withheld reasons).
    func testEachScopeCauseNamesOnlyTheRowsItTook() throws {
        let out = try outputs([
            ("a", [day("2026-12-01"), day("2026-12-02", scope: Self.macsUncounted)]),
            ("b", [day("2026-12-01", scope: Self.kept),
                   day("2026-12-02", scope: Self.sharesWhole)]),
        ])
        let expected = [Self.scopeChanged(Self.shareRows), Self.scopeUnknown(Self.macRows)]
        for lines in [out.csv, out.sheet] {
            let scopeNotes = notes(lines).filter {
                $0.hasPrefix("Unmanaged") || $0.hasPrefix("The devices")
            }
            XCTAssertEqual(scopeNotes, expected)
        }
    }

    /// One workspace flipped and another could not be counted: each cause is said once.
    func testAFlipBesideAnUncountedDaySaysBothCauses() throws {
        let out = try outputs([
            ("a", [day("2026-12-01"), day("2026-12-02", scope: Self.kept)]),
            ("b", [day("2026-12-01"), day("2026-12-02", scope: Self.unknown)]),
        ])
        func scopeNotes(_ lines: [String]) -> [String] {
            notes(lines).filter { $0.hasPrefix("Unmanaged") || $0.hasPrefix("The devices") }
        }
        XCTAssertEqual(scopeNotes(out.csv), [Self.scopeChanged(), Self.scopeUnknown()])
        XCTAssertEqual(scopeNotes(out.sheet), scopeNotes(out.csv))
    }

    // MARK: The other reasons a Previous is dropped

    func testAChangedStaleRuleSaysSoAndOnlyStaleLosesItsPrevious() throws {
        let out = try outputs([
            ("a", [day("2026-12-01", staleDays: 30), day("2026-12-02", staleDays: 45)]),
            ("b", [day("2026-12-01"), day("2026-12-02")]),
        ])
        XCTAssertEqual(notes(out.csv), [Self.staleRule])
        XCTAssertEqual(notes(out.sheet), [Self.staleRule])
        XCTAssertTrue(out.csv.contains { $0.hasPrefix("Stale Macs,") && $0.hasSuffix(",—,—") })
        XCTAssertTrue(out.csv.contains { $0.hasPrefix("Macs,") && !$0.hasSuffix(",—,—") })
    }

    /// Today's workspaces agree and the definition moved between the two days: the patch figure
    /// is shown, with no Previous. Workspaces that differ today have none at all
    /// (`FleetRollupPatchGroupTests`).
    func testAPatchFigureOnTwoDefinitionsSaysSo() throws {
        let device = DailySummary.deviceWeightedPatchBasis
        let out = try outputs([
            ("a", [day("2026-12-01", patchBasis: nil), day("2026-12-02", patchBasis: device)]),
            ("b", [day("2026-12-01", patchBasis: nil), day("2026-12-02", patchBasis: device)]),
        ])
        XCTAssertEqual(notes(out.csv), [Self.patch])
        XCTAssertEqual(notes(out.sheet), [Self.patch])
    }

    /// Today's workspaces agree and the definition moved between the two days: the score is
    /// shown, with no Previous.
    func testASecurityScoreOnTwoDefinitionsSaysSo() throws {
        let both = members { _ in
            [day("2026-12-01", scoreBasis: "fileVault"),
             day("2026-12-02", scoreBasis: "fileVault,sip")]
        }
        let out = try outputs(both)
        XCTAssertEqual(notes(out.csv), [Self.score])
        XCTAssertEqual(notes(out.sheet), [Self.score])
        XCTAssertFalse(out.csv.contains("Security Score,—,—,—"), "\(out.csv)")
    }

    /// Today's workspaces were scored differently: there is no group score to show, and the
    /// note says so once, in place of the Previous sentence.
    func testAScoreOnTwoDefinitionsTodayIsNoGroupScoreAndSaysSo() throws {
        let out = try outputs([
            ("a", [day("2026-12-01", scoreBasis: "fileVault"),
                   day("2026-12-02", scoreBasis: "fileVault,sip")]),
            ("b", [day("2026-12-01"), day("2026-12-02")]),
        ])
        XCTAssertEqual(notes(out.csv), [Self.scoreGroup])
        XCTAssertEqual(notes(out.sheet), [Self.scoreGroup])
        XCTAssertTrue(out.csv.contains("Security Score,—,—,—"), "\(out.csv)")
    }

    /// Only the checked-in count changed: the factors and weights are the same, so the note says
    /// that, as the Trends note does, and not that the factors changed.
    func testASecurityScoreThatOnlyCountedCheckedInAnotherWaySaysThat() throws {
        let out = try outputs([
            ("a", [day("2026-12-01", scoreBasis: "filevault=15,checked_in=5"),
                   day("2026-12-02", scoreBasis: "filevault=15,checked_in@2=5")]),
            ("b", [day("2026-12-01", scoreBasis: "filevault=15,checked_in@2=5"),
                   day("2026-12-02", scoreBasis: "filevault=15,checked_in@2=5")]),
        ])
        XCTAssertEqual(notes(out.csv), [Self.scoreMark])
        XCTAssertEqual(notes(out.sheet), [Self.scoreMark])
    }

    /// Every default-config workspace that upgrades differs by the `checked_in@2` mark alone: the
    /// score still shows no Previous, and the note says the Checked in rule moved, not that
    /// factors or weights did.
    func testAnUpgradersScoreSaysTheCheckedInRuleChangedNotTheFactors() throws {
        let out = try outputs([
            ("a", [day("2026-12-01", scoreBasis: Self.olderBasis),
                   day("2026-12-02", scoreBasis: Self.upgradedBasis)]),
        ])
        XCTAssertEqual(notes(out.csv), [Self.scoreMark])
        XCTAssertEqual(notes(out.sheet), [Self.scoreMark])
        XCTAssertFalse(keepsItsPrevious("Security Score", out.csv), "\(out.csv)")
    }

    /// The mark beside a changed weight is a change of factors; so is one workspace's weight
    /// change beside another's mark on the days compared: the note that says the most says it.
    func testAWeightChangeBesideTheMarkSaysTheFactorsChanged() throws {
        var heavier = SecurityScoreFactor.nativeDefaults
        heavier[0].weight = 20
        let heavierBasis = SecurityScoreFactor.basis(heavier)
        let alone = try outputs([
            ("a", [day("2026-12-01", scoreBasis: Self.olderBasis),
                   day("2026-12-02", scoreBasis: heavierBasis)]),
        ])
        XCTAssertEqual(notes(alone.csv), [Self.score])
        // Both workspaces end on one definition, so the score shows; the days compared mix a mark
        // with a changed weight.
        let beside = try outputs([
            ("a", [day("2026-12-01", scoreBasis: Self.olderBasis),
                   day("2026-12-02", scoreBasis: Self.upgradedBasis)]),
            ("b", [day("2026-12-01", scoreBasis: heavierBasis),
                   day("2026-12-02", scoreBasis: Self.upgradedBasis)]),
        ])
        XCTAssertEqual(notes(beside.csv), [Self.score])
        XCTAssertEqual(notes(beside.sheet), [Self.score])
    }

    /// The mix note (one workspace marked, one not) comes first, then each reason a previous was
    /// withheld, scope before the rest.
    func testAGroupWithSeveralReasonsSaysEachOnce() throws {
        let out = try outputs([
            ("a", [day("2026-12-01"),
                   day("2026-12-02", scope: Self.kept,
                       patchBasis: DailySummary.deviceWeightedPatchBasis)]),
            ("b", [day("2026-12-01"),
                   day("2026-12-02", patchBasis: DailySummary.deviceWeightedPatchBasis)]),
        ])
        let expected = ["mixed basis: 1 of 2 workspaces leave unmanaged devices out",
                        Self.scopeChanged(), Self.patch]
        XCTAssertEqual(notes(out.csv), expected)
        XCTAssertEqual(notes(out.sheet), expected)
    }

    // MARK: Nothing withheld, nothing said

    func testNoNoteWhenEveryPreviousIsKept() throws {
        for scope in [nil, Self.kept] as [RecordedFleetScope?] {
            let out = try outputs(members { _ in
                [day("2026-12-01", scope: scope), day("2026-12-02", scope: scope)]
            })
            XCTAssertEqual(notes(out.csv), [], "\(String(describing: scope))")
            XCTAssertEqual(notes(out.sheet), [])
            XCTAssertTrue(out.csv.contains { $0.hasPrefix("Macs,") && !$0.hasSuffix(",—,—") })
        }
    }

    /// One workspace counted kept Macs on both days and another counted every Mac on both: the
    /// figures mix, which `mixedScope` says, but every Previous is kept, so nothing is withheld.
    func testAMixedGroupThatDidNotFlipOnlySaysItIsMixed() throws {
        let out = try outputs([
            ("a", [day("2026-12-01", scope: Self.kept), day("2026-12-02", scope: Self.kept)]),
            ("b", [day("2026-12-01"), day("2026-12-02")]),
        ])
        XCTAssertEqual(notes(out.csv),
                       ["mixed basis: 1 of 2 workspaces leave unmanaged devices out"])
        XCTAssertEqual(notes(out.sheet), notes(out.csv))
    }
}
