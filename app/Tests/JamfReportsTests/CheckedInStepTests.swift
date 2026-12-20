import XCTest
@testable import JamfReports

/// The one step the `checked_in@2` basis puts in the Security Score: where it shows, what its
/// note says, and that no comparer reads across it.
final class CheckedInStepTests: XCTestCase {
    private let before = "filevault=15,sip=10,checked_in=5"
    private let after = "filevault=15,sip=10,checked_in@2=5"

    private func scored(_ date: String, _ basis: String?, score: Double = 85) -> DailySummary {
        DailySummary(
            date: date, totalDevices: 10, fileVaultPct: nil, compliancePct: nil, staleCount: nil,
            osCurrentPct: nil, crowdstrikePct: nil, patchPct: nil, source: "jamf-cli",
            securityScore: score, securityScoreBasis: basis)
    }

    func testTheNoteNamesTheCheckedInChangeNotTheFactors() throws {
        let note = try XCTUnwrap(TrendStore.securityScoreDefinitionNote(
            in: [scored("2026-12-01", before), scored("2026-12-02", after)], edrAgentName: nil))
        XCTAssertTrue(note.contains("measured differently from 2026-12-02"), note)
        XCTAssertTrue(note.contains("\"Checked in\" now leaves out Macs with no usable date"), note)
        XCTAssertFalse(note.contains("Config › Scoring"), note)
        XCTAssertTrue(note.contains("can account for the step there"), note)
        XCTAssertFalse(note.contains("not the fleet"), note)
    }

    /// A build from before the mark can write a later day on a shared workspace: the step then
    /// runs the other way and is still only the checked-in definition.
    func testAReturnToTheOlderDefinitionSaysSoWithoutTheConfigSentence() throws {
        let note = try XCTUnwrap(TrendStore.securityScoreDefinitionNote(
            in: [scored("2026-12-01", after), scored("2026-12-02", before)], edrAgentName: nil))
        XCTAssertTrue(note.contains("measured differently from 2026-12-02"), note)
        XCTAssertTrue(note.contains("\"Checked in\" now counts Macs with no usable date"), note)
        XCTAssertTrue(note.contains("can account for the step there"), note)
        XCTAssertFalse(note.contains("Config › Scoring"), note)
        XCTAssertFalse(note.contains("weighs"), note)
    }

    func testAChangedWeightOnTheSameDayStillGetsTheFactorsNote() throws {
        let note = try XCTUnwrap(TrendStore.securityScoreDefinitionNote(
            in: [scored("2026-12-01", before),
                 scored("2026-12-02", "filevault=20,sip=10,checked_in@2=5")], edrAgentName: nil))
        XCTAssertTrue(note.contains("Config › Scoring"), note)
        XCTAssertTrue(note.contains("the change can account for the step there"), note)
    }

    /// Only the checked-in word carries the mark; an `@7` on another factor is a different word.
    func testAMarkOnAnotherFactorIsNotTheCheckedInStep() throws {
        let note = try XCTUnwrap(TrendStore.securityScoreDefinitionNote(
            in: [scored("2026-12-01", "filevault=20,checked_in=10"),
                 scored("2026-12-02", "filevault@7=20,checked_in=10")], edrAgentName: nil))
        XCTAssertTrue(note.contains("Config › Scoring"), note)
        XCTAssertEqual(SecurityScoreFactor.labels(inBasis: "filevault@7=20,checked_in@2=10"),
                       ["Checked in recently"])
    }

    /// One reading of "only the mark changed", which the Trends note, the group roll-up's note
    /// and the period report's note all ask.
    func testOnlyTheMarkSeparatingTwoBasesIsTold() {
        XCTAssertTrue(SecurityScoreFactor.differOnlyByMark([before, after]))
        XCTAssertTrue(SecurityScoreFactor.differOnlyByMark([after, before, after]))
        XCTAssertFalse(SecurityScoreFactor.differOnlyByMark([before, before]), "one basis")
        XCTAssertFalse(SecurityScoreFactor.differOnlyByMark([nil, nil]), "none recorded")
        XCTAssertFalse(SecurityScoreFactor.differOnlyByMark([before, nil]),
                       "a day with no basis weighed other inputs, not another count")
        XCTAssertFalse(SecurityScoreFactor.differOnlyByMark(
            [before, "filevault=20,sip=10,checked_in@2=5"]), "a weight changed")
        XCTAssertFalse(SecurityScoreFactor.differOnlyByMark(
            [before, after, "filevault=15,checked_in@2=5"]), "a factor left")
    }

    func testTheScoreIsNotComparedAcrossTheStep() {
        let days = [scored("2026-12-01", before), scored("2026-12-02", after, score: 80)]
        XCTAssertFalse(MetricAlertEvaluator.sameBasis(.securityScore, days[1], days[0]))
        XCTAssertTrue(MetricAlertEvaluator.sameBasis(
            .securityScore, days[1], scored("2026-12-03", after)))
        XCTAssertEqual(TrendStore.definitionChangeDates(of: .securityScore, in: days).count, 1,
                       "Trends breaks the line once, at the step")
    }

    // MARK: Telling the mark from a change of factors

    /// A default-config upgrader's two bases: the same ten native factors, one written with the
    /// `@2` mark, built by the writer and its mark stripper, not typed.
    private let upgraded = SecurityScoreFactor.basis(SecurityScoreFactor.nativeDefaults)
    private var older: String { SecurityScoreFactor.withoutDefinitionMarks(upgraded) }

    /// The 2.12 writer's string for the same factors, typed, so the premise that an upgrader
    /// differs by the mark alone does not rest on the stripper under test.
    func testAWrittenTwoTwelveBasisDiffersFromTheCurrentOneByTheMarkAlone() {
        XCTAssertTrue(SecurityScoreFactor.differOnlyByMark(
            ["filevault=15,sip=10,checked_in=5", "filevault=15,sip=10,checked_in@2=5"]))
        XCTAssertFalse(SecurityScoreFactor.differOnlyByMark(
            ["filevault=15,sip=10,checked_in=5", "filevault=20,sip=10,checked_in@2=5"]))
    }

    func testTheClassifierTellsAMarkFromAFactorChange() {
        XCTAssertTrue(upgraded.contains("checked_in@2"), upgraded)
        XCTAssertFalse(older.contains("@"), older)
        XCTAssertTrue(SecurityScoreFactor.differOnlyByMark([older, upgraded]))
        XCTAssertTrue(SecurityScoreFactor.differOnlyByMark([upgraded, older]))
        XCTAssertFalse(SecurityScoreFactor.differOnlyByMark([upgraded, upgraded]))
        var heavier = SecurityScoreFactor.nativeDefaults
        heavier[0].weight = 20
        XCTAssertFalse(SecurityScoreFactor.differOnlyByMark(
            [older, SecurityScoreFactor.basis(heavier)]))
        XCTAssertFalse(SecurityScoreFactor.differOnlyByMark([nil, upgraded]))
        XCTAssertFalse(SecurityScoreFactor.differOnlyByMark([upgraded, nil]))
    }

    /// The footnote beside a chart marker says what changed, in the direction it changed, and for
    /// a changed weight says the factors did (the Present slide and the Fleet Trend carry it).
    func testTheChartReasonNamesTheCheckedInChangeInEitherDirection() throws {
        let forward = try XCTUnwrap(TrendStore.definitionChangeReason(
            of: .securityScore, in: [scored("2026-12-01", older), scored("2026-12-02", upgraded)]))
        XCTAssertTrue(forward.hasPrefix("\"Checked in\" now leaves out Macs with no usable date"),
                      forward)
        let back = try XCTUnwrap(TrendStore.definitionChangeReason(
            of: .securityScore, in: [scored("2026-12-01", upgraded), scored("2026-12-02", older)]))
        XCTAssertTrue(back.hasPrefix("\"Checked in\" now counts Macs with no usable date"), back)
        var heavier = SecurityScoreFactor.nativeDefaults
        heavier[0].weight = 20
        let weights = try XCTUnwrap(TrendStore.definitionChangeReason(
            of: .securityScore,
            in: [scored("2026-12-01", upgraded),
                 scored("2026-12-02", SecurityScoreFactor.basis(heavier))]))
        XCTAssertTrue(
            weights.hasPrefix("Its factors or their weights changed in Config › Scoring"), weights)
        let beforeTheBasis = try XCTUnwrap(TrendStore.definitionChangeReason(
            of: .securityScore, in: [scored("2026-12-01", nil), scored("2026-12-02", upgraded)]))
        XCTAssertTrue(beforeTheBasis.hasPrefix("Its factors or their weights changed"),
                      beforeTheBasis)
    }

    /// A day with no recorded basis says nothing of what changed, as its note does not.
    func testADayWithNoBasisHasNoChartReason() {
        XCTAssertNil(TrendStore.definitionChangeReason(
            of: .securityScore, in: [scored("2026-12-01", upgraded), scored("2026-12-02", nil)]))
    }

    /// The reason is English: it reaches the workbook, the HTML report and a slide, never a
    /// translated screen.
    func testTheChartReasonStaysEnglishUnderPseudoLocalization() throws {
        let reason = try Localization.$isPseudo.withValue(true) {
            try XCTUnwrap(TrendStore.definitionChangeReason(
                of: .securityScore,
                in: [scored("2026-12-01", older), scored("2026-12-02", upgraded)]))
        }
        XCTAssertFalse(reason.contains("\u{27E6}"), reason)
    }
}
