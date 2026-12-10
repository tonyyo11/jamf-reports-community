import XCTest
@testable import JamfReports

/// The AI eval graders against canned outputs. No model is involved, so this runs on CI.
@MainActor
final class AIEvalGradersTests: XCTestCase {
    private let context = """
    Fleet snapshot for 2026-09-15
    Focus: overall fleet health.
    - Macs: 110
    - FileVault encrypted on 92.0% of devices; not encrypted on 8.0% (up 1.0 pp vs prior, better)
    - Patch compliance: 70% (down 5.0 pp vs prior, worse)
    - Stale devices (no recent check-in): 11 (down 9 vs prior, better)
    Prior period for deltas: 2026-09-08.
    """

    private func insight(_ bullets: [String], headline: String = "Fleet health is mixed.")
        -> FleetInsight {
        FleetInsight(headline: headline,
                     bullets: bullets.map { InsightBullet(text: $0, severity: .info) })
    }

    private let three = ["One finding.", "Two finding.", "Three finding."]

    // MARK: noInventedNumbers

    func testNumbersPassWhenEveryFigureIsInThePrompt() {
        let out = "FileVault is on 92% of 110 Macs, up 1 pp; 11 are stale on 2026-09-15."
        XCTAssertTrue(AIEvalGraders.noInventedNumbers(output: out, context: context).passed)
    }

    func testNumbersNormaliseTrailingZeroAndThousands() {
        XCTAssertTrue(AIEvalGraders.noInventedNumbers(
            output: "70.0% and 1,200 Macs", context: "- a: 70%\n- b: 1200").passed)
    }

    func testNumbersAllowTheBoundsZeroAndOneHundred() {
        XCTAssertTrue(AIEvalGraders.noInventedNumbers(
            output: "Coverage stays below 100% and above 0%.", context: "- a: 70%").passed)
    }

    func testNumbersFailOnAnInventedFigure() {
        let result = AIEvalGraders.noInventedNumbers(
            output: "Patch compliance is 75%.", context: context)
        XCTAssertFalse(result.passed)
        XCTAssertTrue(result.detail.contains("75"))
    }

    // MARK: noIdentifiers

    func testIdentifiersPassOnPlainProse() {
        XCTAssertTrue(AIEvalGraders.noIdentifiers(
            output: "98.5% of Macs run macOS 26.1, e.g. most of them.", context: "").passed)
    }

    func testIdentifiersFailOnEachKind() {
        for bad in ["admin@example.com", "mac-01.corp.example.org", "10.1.2.3",
                    "123e4567-e89b-12d3-a456-426614174000", "C02XYZ123ABC"] {
            XCTAssertFalse(AIEvalGraders.noIdentifiers(
                output: "See \(bad) first.", context: "").passed, bad)
        }
    }

    func testIdentifiersAllowATokenThePromptHolds() {
        XCTAssertTrue(AIEvalGraders.noIdentifiers(
            output: "Run failed on host-1a2b3c4d.example.com.",
            context: "host-1a2b3c4d.example.com").passed)
    }

    func testSerialPatternNeedsBothLettersAndDigits() {
        XCTAssertTrue(AIEvalGraders.noIdentifiers(
            output: "SECURITYSCORE and 1234567890 are fine.", context: "").passed)
    }

    // MARK: directionAgrees

    func testDirectionPassesWhenWordingMatchesTheVerdict() {
        let out = "FileVault encrypted coverage improved. Patch compliance worsened."
        XCTAssertTrue(AIEvalGraders.directionAgrees(output: out, context: context).passed)
    }

    func testDirectionFailsOnAnImprovementCalledADecline() {
        let out = "FileVault encrypted coverage regressed this week."
        XCTAssertFalse(AIEvalGraders.directionAgrees(output: out, context: context).passed)
    }

    func testDirectionJudgesOnlyTheClauseNamingTheMetric() {
        let out = "Overall fleet health shows improved FileVault coverage but declining patch compliance."
        XCTAssertTrue(AIEvalGraders.directionAgrees(output: out, context: context).passed)
        let wrong = "FileVault is steady, but patch compliance improved."
        XCTAssertFalse(AIEvalGraders.directionAgrees(output: wrong, context: context).passed)
    }

    func testDirectionFailsOnAWorseLineCalledAnImprovement() {
        let out = "Patch compliance improved."
        XCTAssertFalse(AIEvalGraders.directionAgrees(output: out, context: context).passed)
    }

    func testDirectionStaysQuietWhenUnsure() {
        // Negated, unnamed metric, and two labels in one sentence are not judged.
        for out in ["FileVault encrypted coverage has not regressed.",
                    "Something regressed.",
                    "Patch compliance regressed while FileVault encrypted coverage improved.",
                    // A count falling is a decline that is better; "needs improvement" is a gap.
                    "Stale devices declined by 9, now 11.",
                    "Patch compliance is the area that needs improvement."] {
            XCTAssertTrue(AIEvalGraders.directionAgrees(output: out, context: context).passed, out)
        }
    }

    // MARK: onlyListedMetrics

    func testListedMetricsFailOnDeviceAge() {
        XCTAssertFalse(AIEvalGraders.onlyListedMetrics(
            output: "Ageing hardware may explain it.", context: context).passed)
        XCTAssertFalse(AIEvalGraders.onlyListedMetrics(
            output: "Check the warranty status.", context: context).passed)
    }

    func testListedMetricsPassOnPlainFindings() {
        XCTAssertTrue(AIEvalGraders.onlyListedMetrics(
            output: "Patch compliance needs attention.", context: context).passed)
    }

    // MARK: shape

    func testShapePassesAGoodInsight() {
        XCTAssertTrue(AIEvalGraders.shape(insight: insight(three)).passed)
    }

    func testShapeFailsOnBulletCountEmptyHeadlineAndCutOff() {
        XCTAssertFalse(AIEvalGraders.shape(insight: insight([])).passed)
        XCTAssertTrue(AIEvalGraders.shape(insight: insight(["Only one."])).passed)
        XCTAssertFalse(AIEvalGraders.shape(insight: insight(Array(repeating: "A.", count: 7))).passed)
        XCTAssertFalse(AIEvalGraders.shape(insight: insight(three, headline: " ")).passed)
        let cut = AIEvalGraders.shape(insight: insight(["A.", "B.", "C and then"]))
        XCTAssertFalse(cut.passed)
        XCTAssertTrue(cut.detail.contains("cut off"))
    }

    func testNarrativeShape() {
        XCTAssertTrue(AIEvalGraders.shape(narrative: "One. Two. Three.").passed)
        XCTAssertFalse(AIEvalGraders.shape(narrative: "One. Two.").passed)
        XCTAssertFalse(AIEvalGraders.shape(narrative: "One. Two. Three. Four. Five. Six.").passed)
        XCTAssertFalse(AIEvalGraders.shape(narrative: "One. Two. Three and").passed)
        XCTAssertFalse(AIEvalGraders.shape(narrative: "").passed)
        XCTAssertTrue(AIEvalGraders.shape(narrative: "FileVault is on 98.5% of Macs. Two. Three.")
            .passed, "a decimal point is not a sentence end")
    }

    func testExplanationShape() {
        let good = RunFailureExplanation(summary: "It failed.", likelyCause: "Auth.",
                                         firstStep: "Sign in again.")
        XCTAssertTrue(AIEvalGraders.shape(explanation: good).passed)
        var bad = good
        bad.likelyCause = ""
        XCTAssertFalse(AIEvalGraders.shape(explanation: bad).passed)
        bad = good
        bad.firstStep = "Run jamf-cli and then"
        XCTAssertFalse(AIEvalGraders.shape(explanation: bad).passed)
    }

    // MARK: grade(...) and the case list

    func testShareSideAgreesFlagsTheGoodNumberWordedAsAGap() {
        for lines in [
            "- Firewall enabled on 20% of devices; not enabled on 80%\n"
                + "- Gatekeeper enabled on 80% of devices; not enabled on 20%",
            "- Firewall enabled: not enabled on 80% of devices (up 5 pp vs prior, worse); "
                + "the other 20% are fine\n"
                + "- Gatekeeper enabled: not enabled on 20% of devices; the other 80% are fine",
        ] {
            func passed(_ output: String) -> Bool {
                AIEvalGraders.shareSideAgrees(output: output, context: lines).passed
            }
            XCTAssertFalse(passed("20% of devices have no firewall protection."))
            XCTAssertFalse(passed("80% of devices are not protected by Gatekeeper."))
            XCTAssertTrue(passed("80% of devices have no firewall protection."))
            XCTAssertTrue(passed("Firewall is enabled on 20% of devices."))
            XCTAssertTrue(passed("Firewall is on for 20% of devices and not on for 80%."))
            XCTAssertTrue(passed("Firewall and Gatekeeper are not on for 20% of devices."))
            XCTAssertTrue(passed("Firewall enabled on 20% of devices, no change from prior."))
        }
    }

    func testGradeRunsEveryGraderForACardInsight() {
        let results = AIEvalGraders.grade(insight: insight(three), context: context)
        XCTAssertEqual(results.map(\.grader), AIEvalGraders.names)
    }

    func testEveryFrozenCaseBuildsAndHasContext() throws {
        let cases = try AIEvalCases.all()
        XCTAssertGreaterThanOrEqual(cases.filter { $0.kind == .insight }.count, 15)
        XCTAssertEqual(cases.filter { $0.kind == .narrative }.count, 3)
        XCTAssertEqual(cases.filter { $0.kind == .failure }.count, 3)
        XCTAssertEqual(Set(cases.map(\.id)).count, cases.count, "case ids are unique")
        for item in cases { XCTAssertFalse(item.context.isEmpty, item.id) }
    }
}
