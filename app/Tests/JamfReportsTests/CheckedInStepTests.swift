import XCTest
@testable import JamfReports

/// The one step the `checked_in@2` basis puts in the Security Score: where it shows, what its
/// note says, and that no comparer reads across it.
final class CheckedInStepTests: XCTestCase {
    private let before = "filevault=15,sip=10,checked_in=5"
    private let after = "filevault=15,sip=10,checked_in@2=5"

    private func scored(_ date: String, _ basis: String, score: Double = 85) -> DailySummary {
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
}
