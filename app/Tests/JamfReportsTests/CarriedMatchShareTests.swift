import XCTest
@testable import JamfReports

/// A match share a run could not measure is kept from earlier in the day (`withEnvironment`,
/// `filling(from:)`). The day names the share it kept, so a rule on the current figure skips it
/// while the day still serves as a drop baseline, having been measured that day.
final class CarriedMatchShareTests: XCTestCase {
    private let share = MobileSummary.Share(met: 4, of: 5)

    private func day(
        _ date: String = "2026-12-18", protect: MobileSummary.Share? = nil,
        securityCloud: MobileSummary.Share? = nil, carried: CarriedMatches? = nil
    ) -> DailySummary {
        DailySummary(
            date: date, totalDevices: 10, fileVaultPct: nil, compliancePct: nil, staleCount: nil,
            osCurrentPct: nil, crowdstrikePct: nil, patchPct: nil, source: "jamf-cli",
            protectMatched: protect, securityCloudMatched: securityCloud, matchesCarried: carried)
    }

    private func protectFigures(matched: MobileSummary.Share?, withheld: Bool)
        -> ProtectSummaryFigures {
        ProtectSummaryFigures(
            computers: .init(count: 7, matched: matched, matchWithheld: withheld))
    }

    private func securityCloudFigures(matched: MobileSummary.Share?, withheld: Bool)
        -> SecurityCloudSummaryFigures {
        SecurityCloudSummaryFigures(
            count: 7, matched: matched, riskCounts: nil, matchWithheld: withheld)
    }

    // MARK: Marking

    func testAWithheldMatchMarksTheShareItKeepsAndAMeasuredOneClearsTheMark() {
        let kept = day(protect: share, securityCloud: share).withEnvironment(
            products: nil, protect: protectFigures(matched: nil, withheld: true),
            securityCloud: securityCloudFigures(matched: nil, withheld: true))
        XCTAssertEqual(kept.protectMatched, share)
        XCTAssertEqual(kept.matchesCarried, CarriedMatches(protect: true, securityCloud: true))

        let measured = kept.withEnvironment(
            products: nil, protect: protectFigures(matched: .init(met: 5, of: 5), withheld: false))
        XCTAssertEqual(measured.matchesCarried, CarriedMatches(protect: false, securityCloud: true),
                       "a run that measures one share clears that mark and leaves the other")
        let onlySecurityCloud = measured.withEnvironment(
            products: nil, protect: nil,
            securityCloud: securityCloudFigures(matched: .init(met: 1, of: 1), withheld: false))
        XCTAssertEqual(onlySecurityCloud.matchesCarried, CarriedMatches(protect: true),
                       "a run that measures only Security Cloud did not measure the Protect share")
        let both = measured.withEnvironment(
            products: nil, protect: protectFigures(matched: .init(met: 5, of: 5), withheld: false),
            securityCloud: securityCloudFigures(matched: .init(met: 1, of: 1), withheld: false))
        XCTAssertNil(both.matchesCarried)
    }

    /// A run that rewrites the day but landed no rows of a product did not measure that product's
    /// share: the earlier run's stands, marked, until a run measures it.
    func testARunWithNoRowsOfAProductMarksTheShareItLeavesInTheDay() {
        let rewritten = day(protect: share, securityCloud: share).withEnvironment(
            products: ["jamf-pro"], protect: nil, securityCloud: nil)
        XCTAssertEqual(rewritten.matchesCarried, CarriedMatches(protect: true, securityCloud: true))
        let oneProduct = day(protect: share, securityCloud: share).withEnvironment(
            products: nil, protect: protectFigures(matched: .init(met: 5, of: 5), withheld: false))
        XCTAssertEqual(oneProduct.matchesCarried, CarriedMatches(securityCloud: true),
                       "the share this run measured is clear; the one it did not touch is marked")
        let alertsOnly = day(protect: share).withEnvironment(
            products: nil,
            protect: ProtectSummaryFigures(computers: nil, alerts: .init(open: 1, counts: nil)))
        XCTAssertEqual(alertsOnly.matchesCarried, CarriedMatches(protect: true),
                       "Protect alerts landed, the computers match did not")
        XCTAssertNil(day().withEnvironment(products: ["jamf-pro"], protect: nil).matchesCarried,
                     "no share, no mark")
    }

    /// The environment rewrite marks through the same type, so it must not drop the score's mark.
    func testAnEnvironmentRewriteKeepsTheScoresMark() {
        let kept = DailySummary(
            date: "2026-12-18", totalDevices: 10, fileVaultPct: nil, compliancePct: nil,
            staleCount: nil, osCurrentPct: nil, crowdstrikePct: nil, patchPct: nil,
            source: "jamf-cli", securityScore: 80,
            matchesCarried: CarriedMatches(securityScore: true))
        let rewritten = kept.withEnvironment(
            products: nil, protect: protectFigures(matched: .init(met: 5, of: 5), withheld: false))
        XCTAssertEqual(rewritten.matchesCarried, CarriedMatches(securityScore: true))
    }

    func testAShareThatIsNotThereIsNeverMarkedAndAShareThisRunDoesNotTouchKeepsItsMark() {
        let none = day().withEnvironment(
            products: nil, protect: protectFigures(matched: nil, withheld: true))
        XCTAssertNil(none.matchesCarried, "no share was kept, so none is marked")
        let marked = day(protect: share, carried: CarriedMatches(protect: true))
        let untouched = marked.withEnvironment(
            products: nil, protect: nil,
            securityCloud: securityCloudFigures(matched: nil, withheld: false))
        XCTAssertEqual(untouched.matchesCarried, CarriedMatches(protect: true))
        let blanked = marked.withEnvironment(
            products: nil, protect: protectFigures(matched: nil, withheld: false))
        XCTAssertNil(blanked.protectMatched, "a match this run made as nothing replaces the share")
        XCTAssertNil(blanked.matchesCarried)
    }

    // MARK: filling

    /// A rebuild that landed no Protect or Security Cloud rows measured neither share, so the one
    /// it takes from the older day is kept, not measured, whether or not that day marked it.
    func testFillingMarksEveryShareItTakesFromTheOlderDay() {
        let older = day(
            protect: share, securityCloud: share, carried: CarriedMatches(protect: true))
        let filled = day().filling(from: older)
        XCTAssertEqual(filled.protectMatched, share)
        XCTAssertEqual(filled.matchesCarried, CarriedMatches(protect: true, securityCloud: true))
        let measuredEarlier = day().filling(from: day(protect: share, securityCloud: share))
        XCTAssertEqual(measuredEarlier.matchesCarried,
                       CarriedMatches(protect: true, securityCloud: true))
        XCTAssertTrue(AlertMetric.protectMatchedPct.isCarried(in: measuredEarlier))
        XCTAssertTrue(AlertMetric.securityCloudMatchedPct.isCarried(in: measuredEarlier))
        XCTAssertNil(day().filling(from: day()).matchesCarried, "no share is kept, none is marked")
        let oneShare = day().filling(from: day(protect: share))
        XCTAssertEqual(oneShare.matchesCarried, CarriedMatches(protect: true))

        // A day whose own score is already a kept one stays marked after a fill.
        let marked = DailySummary(
            date: "2026-12-21", totalDevices: 10, fileVaultPct: nil, compliancePct: nil,
            staleCount: nil, osCurrentPct: nil, crowdstrikePct: nil, patchPct: nil,
            source: "jamf-cli", securityScore: 80,
            matchesCarried: CarriedMatches(securityScore: true))
        XCTAssertEqual(marked.filling(from: day()).matchesCarried?.securityScore, true)
    }

    func testFillingKeepsTheNewDaysOwnShareAndItsMarkOverTheOlderDays() {
        let older = day(protect: share, carried: CarriedMatches(protect: true))
        let own = day(protect: .init(met: 5, of: 5)).filling(from: older)
        XCTAssertEqual(own.protectMatched, .init(met: 5, of: 5))
        XCTAssertNil(own.matchesCarried, "the older day's mark describes the older share")
        let ownMarked = day(protect: .init(met: 5, of: 5), carried: CarriedMatches(protect: true))
            .filling(from: day())
        XCTAssertEqual(ownMarked.matchesCarried, CarriedMatches(protect: true))
    }

    // MARK: Stored form

    func testTheMarkRoundTripsAndADayWithoutItDecodesAsBefore() throws {
        let marked = day(protect: share, carried: CarriedMatches(protect: true))
        let decoded = try SummaryJSONParser.decode(JSONEncoder().encode(marked))
        XCTAssertEqual(decoded.matchesCarried, CarriedMatches(protect: true))
        let plain = try JSONEncoder().encode(day(protect: share))
        XCTAssertFalse(String(decoding: plain, as: UTF8.self).contains("matchesCarried"))
        XCTAssertNil(try SummaryJSONParser.decode(plain).matchesCarried)
    }

    func testAMalformedOrOrphanMarkReadsAsNoMarkAndNeverCostsTheDay() throws {
        let json = #"""
        {"date":"2026-12-18","totalDevices":3,"source":"jamf-cli",
         "protectMatched":{"met":1,"of":2},"matchesCarried":"yes"}
        """#
        let malformed = try SummaryJSONParser.decode(Data(json.utf8))
        XCTAssertNil(malformed.matchesCarried)
        XCTAssertEqual(malformed.protectMatched, .init(met: 1, of: 2))
        let orphan = #"""
        {"date":"2026-12-18","totalDevices":3,"source":"jamf-cli",
         "protectMatched":{"met":1,"of":2},
         "matchesCarried":{"protect":true,"securityCloud":true,"other":true}}
        """#
        XCTAssertEqual(
            try SummaryJSONParser.decode(Data(orphan.utf8)).matchesCarried,
            CarriedMatches(protect: true),
            "a mark for a share the day does not hold is dropped, an unknown name is ignored")
        let odd = #"""
        {"date":"2026-12-18","totalDevices":3,"source":"jamf-cli",
         "protectMatched":{"met":1,"of":2},"securityCloudMatched":{"met":1,"of":2},
         "matchesCarried":{"protect":"yes","securityCloud":true}}
        """#
        XCTAssertEqual(
            try SummaryJSONParser.decode(Data(odd.utf8)).matchesCarried,
            CarriedMatches(securityCloud: true), "one odd value costs only its own mark")
    }

    // MARK: Alerts

    private func below(_ metric: String) -> AlertRule {
        AlertRule(metric: metric, when: "below", threshold: 90)
    }

    private func drop(_ metric: String) -> AlertRule {
        AlertRule(metric: metric, when: "drops_more_than", threshold: 5)
    }

    func testARuleOnTheCurrentFigureSkipsAShareThatWasKeptNotMeasured() {
        let rules = [below("protect_matched_pct"), below("security_cloud_matched_pct")]
        let measured = day(protect: .init(met: 1, of: 2), securityCloud: .init(met: 1, of: 2))
        XCTAssertEqual(MetricAlertEvaluator.evaluate(
            rules: rules, current: measured, prior: nil).count, 2, "set up: both rules fire")
        let kept = day(
            protect: .init(met: 1, of: 2), securityCloud: .init(met: 1, of: 2),
            carried: CarriedMatches(protect: true))
        XCTAssertEqual(
            MetricAlertEvaluator.evaluate(rules: rules, current: kept, prior: nil)
                .map(\.metricLabel), ["Security Cloud match with inventory"],
            "only the kept share's rule skips")
    }

    func testADropRuleSkipsAKeptCurrentShareButUsesAKeptDayAsTheBaseline() {
        let rules = [drop("protect_matched_pct")]
        let high = day("2026-12-17", protect: .init(met: 5, of: 5))
        let low = day("2026-12-18", protect: .init(met: 1, of: 5))
        XCTAssertEqual(MetricAlertEvaluator.evaluate(
            rules: rules, current: low, prior: high).count, 1, "set up: the drop fires")
        let keptCurrent = day(
            "2026-12-18", protect: .init(met: 1, of: 5), carried: CarriedMatches(protect: true))
        XCTAssertTrue(MetricAlertEvaluator.evaluate(
            rules: rules, current: keptCurrent, prior: high).isEmpty)
        let keptPrior = day(
            "2026-12-17", protect: .init(met: 5, of: 5), carried: CarriedMatches(protect: true))
        XCTAssertEqual(MetricAlertEvaluator.evaluate(
            rules: rules, current: low, prior: keptPrior).count, 1,
            "the baseline was measured that day, so it still counts")
    }

    /// A rule that waits is named in Run History, once per rule, and only while its share is kept.
    func testARuleWaitingOnAKeptShareIsNamedInTheRunLog() {
        let rules = [below("protect_matched_pct"), below("file_vault_pct")]
        let kept = day(protect: .init(met: 1, of: 2), carried: CarriedMatches(protect: true))
        XCTAssertEqual(ScheduledRunSignals.waitingRuleLines(rules: rules, current: kept), [
            "[info] alert rule for protect_matched_pct is waiting: its figure was kept from "
                + "an earlier run today and no run has measured it since.",
        ])
        let measured = day(protect: .init(met: 1, of: 2))
        XCTAssertTrue(ScheduledRunSignals.waitingRuleLines(rules: rules, current: measured).isEmpty)
    }

    func testASkippedRuleReturnsNoHitAndFiresOnceTheShareIsMeasured() {
        let rules = [below("protect_matched_pct")]
        let kept = day(
            protect: .init(met: 1, of: 2), carried: CarriedMatches(protect: true))
        XCTAssertTrue(ScheduledRunSignals.evaluateHits(
            rules: rules, current: kept, history: [kept]).isEmpty)
        let measured = day(protect: .init(met: 1, of: 2))
        XCTAssertEqual(ScheduledRunSignals.evaluateHits(
            rules: rules, current: measured, history: [measured]).count, 1)
    }

    /// A failed send records nothing, so the rule is retried; a retry run that kept the share
    /// sends nothing, and the next run that measures the share sends it.
    func testARuleWhoseSendFailedWaitsForARunThatMeasuresTheShare() throws {
        let workspace = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-carried-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: workspace) }
        let ledger = MetricAlertLedger(workspace: workspace)
        let rules = [below("protect_matched_pct")]
        func cardsToSend(_ today: DailySummary) -> [String] {
            let keys = ScheduledRunSignals.evaluateHits(
                rules: rules, current: today, history: [today])
                .map(MetricAlertEvaluator.dedupKey(for:))
            return ledger.pendingKeys(day: today.date, keys: keys)
        }
        let share = MobileSummary.Share(met: 1, of: 2)
        XCTAssertEqual(
            cardsToSend(day("2026-12-18", protect: share)).count, 1,
            "set up: the run that measured it has a card, and its send fails (nothing recorded)")
        let retry = day("2026-12-18", protect: share, carried: CarriedMatches(protect: true))
        XCTAssertTrue(cardsToSend(retry).isEmpty, "the retry kept the share: no card")
        XCTAssertEqual(
            cardsToSend(day("2026-12-19", protect: share)).count, 1,
            "the next run that measures it sends")
    }
}
