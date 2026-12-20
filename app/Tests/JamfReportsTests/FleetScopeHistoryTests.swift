import Foundation
import XCTest
@testable import JamfReports

extension DailySummary {
    /// This day as a build that recorded `scope` wrote it, for tests that start from a summary
    /// the real writer made. The marker is a stored basis, so this goes through the JSON a
    /// summary file holds.
    func recording(_ scope: RecordedFleetScope) throws -> DailySummary {
        var object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(self)) as? [String: Any])
        let marker: Any = try JSONSerialization.jsonObject(with: JSONEncoder().encode(scope))
        object["fleetScope"] = marker
        return try JSONDecoder().decode(
            DailySummary.self, from: JSONSerialization.data(withJSONObject: object))
    }
}

/// History under `devices.exclude_unmanaged` (spec Design 6): a day that left unmanaged devices
/// out is a different basis from one that did not, for every figure of the population the scope
/// changes. The honesty gate is the metric-by-metric tests: a scoped day beside an unscoped day
/// is not comparable for any figure marked scoped or conditional.
final class FleetScopeHistoryTests: XCTestCase {

    // MARK: Fixtures

    private static let out = RecordedFleetScope(
        macsKey: RecordedFleetScope.unmanagedOut, mobileKey: RecordedFleetScope.unmanagedOut,
        macsBase: "security", macsLeftOut: 4, mobileLeftOut: 2, macsUnknown: 1)
    private static let wholeSecurity = RecordedFleetScope(
        macsKey: RecordedFleetScope.unmanagedOut, mobileKey: RecordedFleetScope.unmanagedOut,
        securityWholeFleet: true, macsLeftOut: 4, mobileLeftOut: 2)
    /// The run could scope no population (`computers` unreadable): its own basis.
    private static let uncounted = RecordedFleetScope(key: nil)

    private let share = MobileSummary.Share(met: 3, of: 4)

    private func mobile() -> MobileSummary {
        var inner = MobileSummary(managed: 5, unmanaged: 0)
        var mobile = MobileSummary(managed: 20, unmanaged: 0)
        for target in [0, 1] {
            var figures = target == 0 ? mobile : inner
            figures.supervised = share
            figures.passcode = share
            figures.dataProtection = share
            figures.osCurrent = share
            figures.stale = 2
            figures.staleDays = 30
            figures.jailbroken = 0
            if target == 0 { mobile = figures } else { inner = figures }
        }
        mobile.platforms = ["iOS": inner]
        return mobile
    }

    /// A day that carries a value for every figure the scope touches.
    private func day(
        _ date: String, scope: RecordedFleetScope? = nil, devices: Int = 100
    ) -> DailySummary {
        let group = DeploymentSummaryGroup(
            figures: .init(judged: 1, atWarning: 0, atCritical: 0),
            levels: .init(warning: 50, critical: 80))
        return DailySummary(
            date: date, totalDevices: devices, fileVaultPct: 90, compliancePct: 80,
            staleCount: 5, osCurrentPct: 70, crowdstrikePct: 60, patchPct: 50,
            source: "jamf-cli", sipPct: 91, firewallPct: 92, gatekeeperPct: 93,
            secureBootPct: 94, bootstrapPct: 95, xprotectPct: 96, cvePct: 97, mscpScorePct: 88,
            securityScore: 77, actionItemsP0: 1, complianceIsProxy: false,
            patchPctBasis: DailySummary.deviceWeightedPatchBasis, securityScoreBasis: "a=1",
            securityAgentCoverage: ["Agent": 50], mobile: mobile(),
            protectComputerCount: 5, protectMatched: share, protectOpenAlerts: 1,
            protectSignaturesBehind: share, protectAgentBehind: share, protectDisconnected: share,
            securityCloudDeviceCount: 4, securityCloudMatched: share,
            securityCloudRiskCounts: ["high": 1, "medium": 1],
            jamfProNotificationCount: 1, lapsPendingCount: 1, adeSyncFailingCount: 0,
            appInstallersHealth: group, patchPolicyHealth: group,
            staleRule: RecordedStaleRule(StaleRule(days: 30)),
            staleAges: StaleAgeCounts([(age: .days(40), flag: false)]),
            fleetScope: scope
        ).withEnvironment(
            products: nil, protect: nil,
            management: ManagementSummaryFigures(management: ManagementSummary(
                basis: ManagementSummary.definition, mdmProfileNotExpired: share,
                userApprovedMdm: share, automatedEnrollment: share, attested: share)))
    }

    /// Every figure `TrendSeries.Metric` names, the per-agent and per-platform lines included.
    private var everyMetric: [TrendSeries.Metric] {
        let lines = TrendSeries.MobileFigure.allCases.map { TrendSeries.Metric.mobilePlatform("iOS", $0) }
        return TrendSeries.Metric.allCases + TrendSeries.Metric.mobileMetrics
            + TrendSeries.Metric.protectMetrics + TrendSeries.Metric.securityCloudMetrics
            + TrendSeries.Metric.serverHealthMetrics + TrendSeries.Metric.deploymentMetrics
            + TrendSeries.Metric.managementMetrics
            + [.agent("Agent")] + lines
    }

    // MARK: The metric table (Design 6)

    func testEveryTrendMetricHasTheClassTheSpecTableGivesIt() {
        let scoped: [TrendSeries.Metric] = [
            .stability, .activeDevices, .stale, .managedDevices, .osCurrent, .protectMatched,
        ] + TrendSeries.Metric.mobileMetrics
            + TrendSeries.MobileFigure.allCases.map { .mobilePlatform("iOS", $0) }
        let conditional: [TrendSeries.Metric] = [
            .fileVault, .sip, .firewall, .gatekeeper, .securityScore,
        ]
        for metric in everyMetric {
            let expected: ScopeReach
            if metric == .securityCloudMatched {
                // It matches the rows of the Macs and of the mobile devices both.
                expected = .macsAndMobile
            } else if scoped.contains(metric) {
                expected = metric.isMobile || metric.isPlatformLine ? .mobile : .macs
            } else if conditional.contains(metric) {
                expected = .security
            } else {
                expected = .none
            }
            XCTAssertEqual(metric.scopeReach, expected, metric.rawValue)
        }
    }

    func testEveryAlertMetricHasTheClassTheSpecTableGivesIt() {
        let macs: Set<AlertMetric> = [
            .osCurrentPct, .staleCount, .totalDevices, .protectMatchedPct,
        ]
        let security: Set<AlertMetric> = [
            .fileVaultPct, .sipPct, .firewallPct, .gatekeeperPct, .secureBootPct, .bootstrapPct,
            .xprotectPct, .cvePct, .securityScore,
        ]
        let mobile: Set<AlertMetric> = [
            .mobileOSCurrentPct, .mobilePasscodePct, .mobileSupervisedPct,
            .mobileDataProtectionPct, .mobileStaleCount, .mobileJailbrokenCount,
        ]
        for metric in AlertMetric.allCases {
            let expected: ScopeReach = macs.contains(metric) ? .macs
                : metric == .securityCloudMatchedPct ? .macsAndMobile
                : security.contains(metric) ? .security
                : mobile.contains(metric) ? .mobile
                : .none
            XCTAssertEqual(metric.scopeReach, expected, metric.rawValue)
        }
    }

    // MARK: Honesty gate: a scoped day beside an unscoped day

    func testAScopedDayBesideAnUnscopedDayIsNotComparableForEveryScopedOrConditionalMetric() {
        let before = day("2026-12-01")
        let after = day("2026-12-02", scope: Self.out)
        for metric in everyMetric {
            // A whole-fleet figure the fixture lacks (a band trend, a credential date) has no
            // series to compare either way; a scoped one must be there or this proves nothing.
            if metric.scopeReach != .none {
                XCTAssertNotNil(
                    TrendStore.trendValue(metric, in: after),
                    "\(metric.rawValue): the fixture must carry the figure, or this proves nothing")
            } else if TrendStore.trendValue(metric, in: after) == nil { continue }
            let comparable = TrendStore.comparablePoints(of: metric, in: [before, after])
            let changes = TrendStore.definitionChangeDates(of: metric, in: [before, after])
            if metric.scopeReach == .none {
                XCTAssertEqual(
                    (comparable ?? [TrendPoint](repeating: .init(date: .now, value: 0), count: 2))
                        .count, 2, "\(metric.rawValue) counts the whole fleet either way")
                XCTAssertTrue(changes.isEmpty, metric.rawValue)
            } else {
                XCTAssertEqual(comparable?.count, 1, "\(metric.rawValue) compared across a flip")
                XCTAssertEqual(changes, [after.parsedDate], metric.rawValue)
                XCTAssertNotNil(
                    TrendStore.definitionChangeReason(of: metric, in: [before, after]),
                    "\(metric.rawValue) marks the step without saying why")
            }
        }
    }

    func testTheAlertGateRefusesAScopeChangeForEveryScopedOrConditionalMetric() {
        let before = day("2026-12-01")
        let after = day("2026-12-02", scope: Self.out)
        for metric in AlertMetric.allCases {
            XCTAssertEqual(
                MetricAlertEvaluator.sameBasis(metric, after, before), metric.scopeReach == .none,
                metric.rawValue)
            XCTAssertEqual(
                MetricAlertEvaluator.sameBasis(metric, before, after), metric.scopeReach == .none,
                metric.rawValue)
            XCTAssertTrue(MetricAlertEvaluator.sameBasis(metric, after, after), metric.rawValue)
            XCTAssertTrue(MetricAlertEvaluator.sameBasis(metric, before, before), metric.rawValue)
        }
    }

    func testADropsMoreThanRuleNeverFiresOnAFlipAndStillFiresWithoutOne() {
        let rule = AlertRule(
            metric: "total_devices", when: "drops_more_than", threshold: 10, lookbackDays: nil)
        let whole = day("2026-12-01", devices: 100)
        let kept = day("2026-12-02", scope: Self.out, devices: 70)
        XCTAssertTrue(
            MetricAlertEvaluator.evaluate(rules: [rule], current: kept, prior: whole).isEmpty,
            "30 unmanaged Macs leaving the total is the setting, not the fleet")
        XCTAssertTrue(
            MetricAlertEvaluator.evaluate(rules: [rule], current: whole, prior: kept).isEmpty)
        let fewer = day("2026-12-02", devices: 70)
        XCTAssertEqual(
            MetricAlertEvaluator.evaluate(rules: [rule], current: fewer, prior: whole).count, 1)
        let alsoKept = day("2026-12-01", scope: Self.out, devices: 100)
        XCTAssertEqual(
            MetricAlertEvaluator.evaluate(rules: [rule], current: kept, prior: alsoKept).count, 1,
            "two scoped days compare")
    }

    func testTheSecurityShareFollowsSecurityWholeFleetAndTheMacTotalDoesNot() {
        let before = day("2026-12-01")
        let after = day("2026-12-02", scope: Self.wholeSecurity)
        XCTAssertEqual(
            TrendStore.comparablePoints(of: .fileVault, in: [before, after])?.count ?? 2, 2,
            "a security share over every Mac compares with an unmarked day")
        XCTAssertTrue(MetricAlertEvaluator.sameBasis(.fileVaultPct, after, before))
        XCTAssertTrue(MetricAlertEvaluator.sameBasis(.securityScore, after, before))
        XCTAssertFalse(MetricAlertEvaluator.sameBasis(.totalDevices, after, before))
        XCTAssertFalse(MetricAlertEvaluator.sameBasis(.staleCount, after, before))
        XCTAssertFalse(MetricAlertEvaluator.sameBasis(.mobileStaleCount, after, before))
    }

    func testTheComplianceFigureIsWholeFleetRealOrProxy() throws {
        let real = day("2026-12-01")
        XCTAssertEqual(real.complianceIsProxy, false)
        XCTAssertTrue(MetricAlertEvaluator.sameBasis(
            .compliancePct, try real.recording(Self.out), real),
            "the real figure counts every ea-results row, so a flip changes nothing")
        XCTAssertEqual(
            TrendStore.comparablePoints(of: .compliance, in: [real, try real.recording(Self.out)])?
                .count, 2)
        var proxy = try XCTUnwrap(
            JSONSerialization.jsonObject(
                with: JSONEncoder().encode(day("2026-12-01"))) as? [String: Any])
        proxy["complianceIsProxy"] = true
        let before = try JSONDecoder().decode(
            DailySummary.self, from: JSONSerialization.data(withJSONObject: proxy))
        let after = try before.recording(Self.out)
        XCTAssertTrue(MetricAlertEvaluator.sameBasis(.compliancePct, after, before))
        XCTAssertEqual(
            TrendStore.comparablePoints(of: .compliance, in: [before, after])?.count, 2)
    }

    func testAPopulationThatCouldNotBeCountedIsABasisOfItsOwn() throws {
        let whole = day("2026-12-01")
        let kept = day("2026-12-02", scope: Self.out)
        let unread = day("2026-12-03", scope: Self.uncounted)
        let keptAgain = day("2026-12-04", scope: Self.out)
        XCTAssertEqual(
            TrendStore.definitionChangeDates(
                of: .managedDevices, in: [kept, unread, keptAgain]).count, 2)
        XCTAssertEqual(
            TrendStore.definitionChangeDates(
                of: .managedDevices, in: [whole, kept, unread, keptAgain]).count, 3)
        let reason = try XCTUnwrap(
            TrendStore.definitionChangeReason(of: .managedDevices, in: [kept, unread]))
        XCTAssertTrue(reason.contains("could not be counted"), reason)
        for metric: AlertMetric in [.totalDevices, .mobileStaleCount, .fileVaultPct] {
            XCTAssertFalse(MetricAlertEvaluator.sameBasis(metric, unread, kept), metric.rawValue)
            XCTAssertFalse(MetricAlertEvaluator.sameBasis(metric, unread, whole), metric.rawValue)
        }
    }

    func testEachPopulationIsComparedByItsOwnKey() {
        let macsOnly = RecordedFleetScope(
            macsKey: RecordedFleetScope.unmanagedOut, mobileKey: nil)
        let before = day("2026-12-01", scope: Self.out)
        let after = day("2026-12-02", scope: macsOnly)
        XCTAssertTrue(MetricAlertEvaluator.sameBasis(.totalDevices, after, before))
        XCTAssertFalse(MetricAlertEvaluator.sameBasis(.mobileStaleCount, after, before))
        XCTAssertFalse(MetricAlertEvaluator.sameBasis(.mobileSupervisedPct, after, before))
    }

    func testTheReasonNamesTheDirectionOfTheFlip() throws {
        let whole = day("2026-12-01")
        let kept = day("2026-12-02", scope: Self.out)
        let out = try XCTUnwrap(
            TrendStore.definitionChangeReason(of: .managedDevices, in: [whole, kept]))
        XCTAssertTrue(out.contains("left out from this day"), out)
        let back = try XCTUnwrap(TrendStore.definitionChangeReason(
            of: .managedDevices, in: [kept, day("2026-12-03")]))
        XCTAssertTrue(back.contains("count again"), back)
        // The scope is the cause when a stale rule is recorded beside it too.
        XCTAssertEqual(TrendStore.definitionChangeReason(of: .stale, in: [whole, kept]), out)
    }

    func testTheStaleRulesKeepTheirReasonBesideTheScope() throws {
        func stale(_ date: String, days: Int, scope: RecordedFleetScope?) -> DailySummary {
            DailySummary(
                date: date, totalDevices: 10, fileVaultPct: nil, compliancePct: nil,
                staleCount: 4, osCurrentPct: nil, crowdstrikePct: nil, patchPct: nil,
                source: "jamf-cli", staleRule: RecordedStaleRule(StaleRule(days: days)),
                fleetScope: scope)
        }
        let kept = [stale("2026-12-01", days: 30, scope: Self.out),
                    stale("2026-12-02", days: 45, scope: Self.out)]
        let reason = try XCTUnwrap(TrendStore.definitionChangeReason(of: .stale, in: kept))
        XCTAssertTrue(reason.contains("45 days") && reason.contains("30 days"), reason)
        XCTAssertFalse(DailySummary.staleComparable(kept[0], kept[1]))
        // A day from before 2.13 records no rule: it takes the rule of the day beside it, and
        // the scope stays a pair with it, never a string that fails to parse back into a rule.
        let legacy = [stale("2026-12-01", days: 30, scope: Self.out),
                      DailySummary(
                        date: "2026-12-02", totalDevices: 10, fileVaultPct: nil,
                        compliancePct: nil, staleCount: 4, osCurrentPct: nil,
                        crowdstrikePct: nil, patchPct: nil, source: "jamf-cli",
                        fleetScope: Self.out)]
        XCTAssertTrue(TrendStore.definitionChangeDates(of: .stale, in: legacy).isEmpty)
        let flipped = [stale("2026-12-01", days: 30, scope: nil),
                       stale("2026-12-02", days: 30, scope: Self.out)]
        XCTAssertEqual(TrendStore.definitionChangeDates(of: .stale, in: flipped).count, 1)
        XCTAssertFalse(DailySummary.staleComparable(flipped[0], flipped[1]))
        XCTAssertTrue(DailySummary.staleRuleComparable(flipped[0], flipped[1]))
    }

    func testTheOtherStaleComparersTakeTheScopeToo() {
        let whole = day("2026-12-01")
        let kept = day("2026-12-02", scope: Self.out)
        XCTAssertFalse(DailySummary.staleComparable(whole, kept))
        XCTAssertFalse(DailySummary.mobileStaleComparable(whole, kept))
        XCTAssertTrue(DailySummary.staleComparable(whole, day("2026-12-03")))
        XCTAssertTrue(DailySummary.mobileStaleComparable(kept, kept))
        XCTAssertFalse(FleetRollup.staleComparable([(kept, whole)]))
        XCTAssertTrue(FleetRollup.staleComparable([(kept, kept)]))
    }

    // MARK: Switch off: nothing changes

    func testWithTheSwitchOffNoSummaryHasAMarkerAndEveryFigureKeepsItsOldResult() throws {
        let days = [day("2026-12-01"), day("2026-12-02")]
        XCTAssertEqual(days[0].scopeBasis(.macs), "")
        let json = try XCTUnwrap(String(
            data: JSONEncoder().encode(days[0]), encoding: .utf8))
        XCTAssertFalse(json.contains("fleetScope"), "absent means whole fleet, never written")
        // A metric with one definition still has none: callers fall back to every point.
        for metric: TrendSeries.Metric in [.managedDevices, .osCurrent, .fileVault, .mobileManaged,
                                           .stability, .protectMatched] {
            XCTAssertNil(TrendStore.comparablePoints(of: metric, in: days), metric.rawValue)
            XCTAssertTrue(TrendStore.definitionChangeDates(of: metric, in: days).isEmpty)
        }
        for metric in AlertMetric.allCases {
            XCTAssertTrue(MetricAlertEvaluator.sameBasis(metric, days[1], days[0]), metric.rawValue)
        }
    }

    // MARK: The marker

    func testTheMarkerRoundTripsAndAnUnreadableOneKeepsTheDay() throws {
        let kept = day("2026-12-02", scope: Self.out)
        let again = try JSONDecoder().decode(
            DailySummary.self, from: JSONEncoder().encode(kept))
        XCTAssertEqual(again.fleetScope, Self.out)
        var object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(kept)) as? [String: Any])
        object["fleetScope"] = "damaged"
        let damaged = try JSONDecoder().decode(
            DailySummary.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertNotNil(damaged.fleetScope, "a marker that does not read never reads as whole fleet")
        XCTAssertEqual(damaged.scopeBasis(.macs), DailySummary.uncountedScope)
        XCTAssertEqual(damaged.totalDevices, 100)
        object["fleetScope"] = ["macsKey": String(repeating: "x", count: 500), "macsLeftOut": -3]
        let bounded = try JSONDecoder().decode(
            DailySummary.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertNil(bounded.fleetScope?.macsKey)
        XCTAssertNil(bounded.fleetScope?.macsLeftOut)
    }

    func testAnImpossibleLeftOutCountFailsTheRangeCheck() throws {
        var object = try XCTUnwrap(
            JSONSerialization.jsonObject(
                with: JSONEncoder().encode(day("2026-12-02", scope: Self.out))) as? [String: Any])
        var scope = try XCTUnwrap(object["fleetScope"] as? [String: Any])
        scope["macsLeftOut"] = SummaryJSONParser.maxSummaryNumber + 1
        object["fleetScope"] = scope
        let data = try JSONSerialization.data(withJSONObject: object)
        XCTAssertThrowsError(try SummaryJSONParser.decode(data))
    }

    private func encodedDay(whole: Any?) throws -> Data {
        var object = try XCTUnwrap(
            JSONSerialization.jsonObject(
                with: JSONEncoder().encode(day("2026-12-02", scope: Self.out))) as? [String: Any])
        var scope = try XCTUnwrap(object["fleetScope"] as? [String: Any])
        scope["macsWholeFleet"] = whole
        object["fleetScope"] = scope
        return try JSONSerialization.data(withJSONObject: object)
    }

    /// The whole-fleet count a marker stores goes through the same decoder and range check as
    /// every other count: kept up to the limit and a damaged value read as none. A value past the
    /// limit is read as none too, where a left-out count past it fails the day: a whole-fleet count
    /// is a sum the writer makes, so past the limit it costs its own field and not the day.
    func testTheStoredWholeFleetCountPassesTheSummaryParser() throws {
        XCTAssertEqual(
            try SummaryJSONParser.decode(encodedDay(whole: 66)).fleetScope?.macsWholeFleet, 66)
        XCTAssertEqual(
            try SummaryJSONParser.decode(encodedDay(whole: 0)).fleetScope?.macsWholeFleet, 0,
            "kept as read: the reader's floor rejects it, the decoder does not judge it")
        let limit = SummaryJSONParser.maxSummaryNumber
        XCTAssertEqual(
            try SummaryJSONParser.decode(encodedDay(whole: limit)).fleetScope?.macsWholeFleet, limit)
        let past = try SummaryJSONParser.decode(encodedDay(whole: limit + 1))
        XCTAssertNil(past.fleetScope?.macsWholeFleet)
        XCTAssertEqual(past.fleetScope?.macsLeftOut, 4, "the day and the rest of the marker read")
        XCTAssertEqual(past.totalDevices, 100)
        for damaged: Any in [-3, 66.5, "many", NSNull()] {
            let read = try SummaryJSONParser.decode(encodedDay(whole: damaged))
            XCTAssertNil(read.fleetScope?.macsWholeFleet, "\(damaged)")
            XCTAssertEqual(read.fleetScope?.macsLeftOut, 4, "the rest of the marker reads")
        }
    }

    // MARK: Same-day rebuild

    private func fresh(
        _ scope: RecordedFleetScope?, devices: Int = 80, live: Bool = false
    ) -> DailySummary {
        DailySummary(
            date: "2026-12-02", totalDevices: devices, fileVaultPct: nil, compliancePct: nil,
            staleCount: nil, osCurrentPct: nil, crowdstrikePct: nil, patchPct: nil,
            source: "jamf-cli", collectionSources: live ? ["computers": "live"] : nil,
            fleetScope: scope)
    }

    func testFillingTakesNoPopulationFigureAcrossAChangeOfScope() {
        let older = day("2026-12-02")
        let filled = fresh(Self.out).filling(from: older)
        XCTAssertNil(filled.fileVaultPct)
        XCTAssertNil(filled.sipPct)
        XCTAssertNil(filled.osCurrentPct)
        XCTAssertNil(filled.staleCount)
        XCTAssertNil(filled.staleRule)
        XCTAssertNil(filled.staleAges)
        XCTAssertNil(filled.securityScore)
        XCTAssertEqual(filled.compliancePct, 80, "compliance counts whole fleet on both days")
        XCTAssertNil(filled.mobile)
        XCTAssertNil(filled.mobileDeviceCount)
        XCTAssertNil(filled.protectMatched)
        XCTAssertNil(filled.securityCloudMatched)
        XCTAssertEqual(filled.crowdstrikePct, 60, "a whole-fleet figure still fills")
        XCTAssertEqual(filled.patchPct, 50)
        XCTAssertEqual(filled.securityAgentCoverage, ["Agent": 50])
        XCTAssertEqual(filled.fleetScope, Self.out, "the marker is this run's")
    }

    func testFillingFromAScopedDayIntoAnUnscopedOneAlsoTakesNothingAndKeepsNil() throws {
        let older = day("2026-12-02", scope: Self.out)
        let filled = fresh(nil).filling(from: older)
        XCTAssertNil(filled.fileVaultPct)
        XCTAssertNil(filled.staleCount)
        XCTAssertNil(filled.mobile)
        XCTAssertNil(filled.fleetScope, "never back-filled from the older day, nil included")
        XCTAssertEqual(filled.crowdstrikePct, 60)
    }

    func testFillingStillFillsWhenTheScopesAgree() throws {
        for scope in [nil, Self.out] as [RecordedFleetScope?] {
            let filled = fresh(scope).filling(from: day("2026-12-02", scope: scope))
            XCTAssertEqual(filled.fileVaultPct, 90)
            XCTAssertEqual(filled.staleCount, 5)
            XCTAssertEqual(filled.osCurrentPct, 70)
            XCTAssertNotNil(filled.mobile)
            XCTAssertEqual(filled.fleetScope, scope)
        }
    }

    func testFillingComparesEachPopulationByItsOwnKey() {
        let macsOnly = RecordedFleetScope(macsKey: RecordedFleetScope.unmanagedOut, mobileKey: nil)
        let filled = fresh(macsOnly).filling(from: day("2026-12-02", scope: Self.out))
        XCTAssertEqual(filled.staleCount, 5, "the Macs were counted alike")
        XCTAssertNil(filled.mobile, "the mobile devices were not")
        XCTAssertNil(filled.mobileDeviceCount)
    }

    func testFillingKeepsThePlatformGroupsOfTheSameScope() {
        let macsOnly = RecordedFleetScope(macsKey: RecordedFleetScope.unmanagedOut, mobileKey: nil)
        let older = DailySummary(
            date: "2026-12-02", totalDevices: 9, fileVaultPct: nil, compliancePct: nil,
            staleCount: nil, osCurrentPct: nil, crowdstrikePct: nil, patchPct: nil,
            source: "jamf-cli",
            osMajorCounts: ["macOS 26": 3, "iOS 26": 4],
            lastSeenBuckets: LastSeenBuckets(
                computers: .init(underOneDay: 1), mobile: .init(underOneDay: 2),
                mobilePlatforms: ["iOS": .init(underOneDay: 2)]),
            osVersionCounts: ["macOS 26.1": 3, "iOS 26.1": 4],
            fleetScope: Self.out)
        let filled = fresh(macsOnly).filling(from: older)
        XCTAssertEqual(filled.osMajorCounts, ["macOS 26": 3])
        XCTAssertEqual(filled.osVersionCounts, ["macOS 26.1": 3])
        XCTAssertEqual(filled.lastSeenBuckets?.computers?.underOneDay, 1)
        XCTAssertNil(filled.lastSeenBuckets?.mobile)
        XCTAssertNil(filled.lastSeenBuckets?.mobilePlatforms)
    }

    func testARebuildIsWrittenWhenTheScopeChangedAndTheNewRunMeasuredTheMacs() {
        let morning = day("2026-12-02")
        XCTAssertTrue(ReportEngine.freshSummaryIsBetter(existing: morning, fresh: fresh(Self.out)))
        XCTAssertTrue(ReportEngine.freshSummaryIsBetter(
            existing: day("2026-12-02", scope: Self.out), fresh: fresh(nil)),
            "the setting was turned off since the morning")
        XCTAssertFalse(ReportEngine.freshSummaryIsBetter(
            existing: morning, fresh: fresh(nil)), "nothing changed and no source landed")
        XCTAssertFalse(ReportEngine.freshSummaryIsBetter(
            existing: day("2026-12-02", scope: Self.out), fresh: fresh(Self.out)))
    }

    func testARunThatCouldNotNameTheUnmanagedMacsNeverReplacesAMeasuredDay() {
        let measured = day("2026-12-02", scope: Self.out)
        let unread = fresh(Self.uncounted, live: true)
        XCTAssertFalse(ReportEngine.freshSummaryIsBetter(existing: measured, fresh: unread),
                       "a live source does not outrank a population it could not name")
        XCTAssertFalse(ReportEngine.freshSummaryIsBetter(
            existing: day("2026-12-02"), fresh: unread))
        // The same run beside a day with no Macs measured has nothing to protect.
        XCTAssertTrue(ReportEngine.freshSummaryIsBetter(
            existing: fresh(nil, devices: 0), fresh: unread))
    }

    func testAnUncountedDayIsNotFrozenByASecondUncountedRun() {
        let first = fresh(Self.uncounted, devices: 80)
        let later = fresh(Self.uncounted, devices: 80, live: true)
        XCTAssertTrue(ReportEngine.freshSummaryIsBetter(existing: first, fresh: later),
                      "a source the later run landed must not wait for tomorrow")
    }

    func testAMobileOnlyRunDoesNotReplaceADayThatCountedMacsUnlessItLeftThemOut() {
        let existing = day("2026-12-02")
        let noMacs = fresh(nil, devices: 0, live: true)
        XCTAssertFalse(ReportEngine.freshSummaryIsBetter(existing: existing, fresh: noMacs))
        let allOut = RecordedFleetScope(
            macsKey: RecordedFleetScope.unmanagedOut, macsLeftOut: 100)
        XCTAssertTrue(
            ReportEngine.freshSummaryIsBetter(existing: existing, fresh: fresh(allOut, devices: 0)),
            "all Macs unmanaged is a measured day, not a missing one")
        let noneKnown = RecordedFleetScope(macsKey: RecordedFleetScope.unmanagedOut)
        XCTAssertFalse(
            ReportEngine.freshSummaryIsBetter(
                existing: existing, fresh: fresh(noneKnown, devices: 0)))
    }

    // MARK: Consumers

    private func periodModel(_ summaries: [DailySummary]) throws -> PeriodReportModel {
        let calendar = Calendar(identifier: .gregorian)
        func date(_ text: String) throws -> Date {
            let parts = text.split(separator: "-").compactMap { Int($0) }
            return try XCTUnwrap(calendar.date(
                from: DateComponents(year: parts[0], month: parts[1], day: parts[2])))
        }
        let period = try XCTUnwrap(ReportPeriod.resolve(
            kind: .explicit(start: try date("2026-12-01"), end: try date("2026-12-05")),
            availableDates: try summaries.map { try date($0.date) },
            now: try date("2026-12-10"), calendar: calendar))
        return PeriodReportModel.build(
            period: period, metrics: PeriodMetricCatalog.fleetMetrics(in: summaries),
            summaries: summaries, eaSnapshots: [], profile: "acme", calendar: calendar)
    }

    func testAPeriodCompareIsNotShownAcrossAFlip() throws {
        let model = try periodModel([day("2026-12-01"), day("2026-12-05", scope: Self.out)])
        XCTAssertTrue(model.rows.contains { $0.scopeChanged })
        for row in model.rows {
            let reach = PeriodReportModel.scopeReach(of: row.metricID)
            XCTAssertEqual(row.scopeChanged, reach != .none && row.startValue != nil
                           && row.endValue != nil, row.metricID)
            if row.scopeChanged {
                XCTAssertNil(row.change, row.metricID)
                XCTAssertTrue(row.definitionChanged, row.metricID)
            }
        }
        let beside = try periodModel([day("2026-12-01", scope: Self.out),
                                      day("2026-12-05", scope: Self.out)])
        XCTAssertFalse(beside.rows.contains { $0.scopeChanged })
    }

    func testEveryPeriodMetricTheModelReadsHasAScopeReach() {
        let sample = day("2026-12-01")
        for id in PeriodReportModel.scopeReaches.keys {
            XCTAssertNotNil(PeriodReportModel.fleetValue(id, sample), "\(id) is read by no row")
        }
        // A metric the model can read and the table lacks would count the whole fleet silently.
        for metric in PeriodMetricCatalog.fleetMetrics(in: [sample])
        where PeriodReportModel.fleetValue(metric.id, sample) != nil {
            XCTAssertNotNil(PeriodReportModel.scopeReaches[metric.id], metric.id)
        }
    }

    /// The period report keys its table by its own ids, so a reach moved in `AlertMetric`'s
    /// table has to move here: each id says what the alert metric for the same figure says.
    func testThePeriodTableAgreesWithTheAlertMetricTable() {
        let alerts: [String: AlertMetric] = [
            "totalDevices": .totalDevices, "osCurrentPct": .osCurrentPct,
            "staleCount": .staleCount, "fileVaultPct": .fileVaultPct, "sipPct": .sipPct,
            "firewallPct": .firewallPct, "gatekeeperPct": .gatekeeperPct,
            "secureBootPct": .secureBootPct, "bootstrapPct": .bootstrapPct,
            "xprotectPct": .xprotectPct, "cvePct": .cvePct, "securityScore": .securityScore,
            "compliancePct": .compliancePct, "patchPct": .patchPct,
            "mscpScorePct": .mscpScorePct]
        for (id, reach) in PeriodReportModel.scopeReaches {
            guard let alert = alerts[id] else {
                XCTAssertEqual(reach, ScopeReach.none, "\(id) has no alert metric and counts all")
                continue
            }
            XCTAssertEqual(reach, alert.scopeReach, id)
        }
        // Both lists name the same ids, so a figure added to one cannot go unchecked.
        XCTAssertEqual(Set(alerts.keys).union(["crowdstrikePct"]),
                       Set(PeriodReportModel.scopeReaches.keys))
    }

    func testTheGlanceTilesSayNotComparableAcrossAFlipForScopedFiguresOnly() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-scope-glance-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let report = HtmlReport(
            config: try ConfigLoader.loadFromString(""),
            dataDir: root.appendingPathComponent("jamf-cli-data", isDirectory: true))
        func html(_ older: DailySummary, _ newer: DailySummary) -> String {
            var inputs = report.loadInputs(for: Set(SectionID.allCases))
            inputs.summaries = [older, newer]
            return report.buildAtAGlance(inputs).html
        }
        let across = html(day("2026-12-01"), day("2026-12-08", scope: Self.out))
        // Security score, on current macOS and stale count the devices; compliance, patch
        // compliance and P0 gaps do not, and keep their comparison.
        XCTAssertEqual(across.components(separatedBy: "Not comparable with the earlier figure")
            .count - 1, 3, across)
        let beside = html(day("2026-12-01", scope: Self.out), day("2026-12-08", scope: Self.out))
        XCTAssertFalse(beside.contains("Not comparable with the earlier figure"), beside)
        XCTAssertFalse(html(day("2026-12-01"), day("2026-12-08"))
            .contains("Not comparable with the earlier figure"))
    }

    func testTheInsightGivesNoPriorAcrossAFlip() throws {
        let whole = day("2026-12-01")
        let kept = day("2026-12-02", scope: Self.out)
        let across = FleetInsightInput.fleet(current: kept, previous: whole)
        let alongside = FleetInsightInput.fleet(
            current: kept, previous: day("2026-12-01", scope: Self.out))
        let scopedLabels = [
            "FileVault encrypted", "OS current", "Firewall enabled", "Security score",
            "Stale devices (no recent check-in)", "Managed mobile devices",
            "Mobile supervised (of managed)", "Stale mobile devices (no recent inventory update)",
        ]
        for label in scopedLabels {
            XCTAssertNil(across.facts.first { $0.label == label }?.prior, label)
            XCTAssertNotNil(alongside.facts.first { $0.label == label }?.prior, label)
        }
        // A whole-fleet figure keeps its prior either way.
        XCTAssertNotNil(across.facts.first { $0.label == "Patch compliance" }?.prior)
        XCTAssertNotNil(
            across.facts.first { $0.label == "P0 action items" || $0.label.contains("P0") }?.prior)
    }

    func testTheOverviewCardDoesNotCompareMobileAcrossAFlip() throws {
        let whole = day("2026-12-01")
        let kept = day("2026-12-02", scope: Self.out)
        let changes = try XCTUnwrap(
            MobileChanges.build(summaries: [whole, kept], format: .standard))
        XCTAssertFalse(changes.rows.isEmpty)
        for row in changes.rows {
            XCTAssertEqual(row.value, "Not comparable", row.id)
        }
        let same = try XCTUnwrap(
            MobileChanges.build(summaries: [day("2026-12-01", scope: Self.out), kept],
                                format: .standard))
        XCTAssertFalse(same.rows.contains { $0.value == "Not comparable" })
    }

    // MARK: Rollup

    func testARollupAcrossAFlipHasNoPriorForAFigureThatCountsTheDevices() {
        let whole = day("2026-12-01")
        let kept = day("2026-12-02", scope: Self.out)
        let pairs: [(current: DailySummary, prior: DailySummary?)] = [(kept, whole)]
        let scope = FleetRollup.scopeComparable(pairs)
        XCTAssertFalse(scope.macs)
        XCTAssertFalse(scope.security)
        let rollup = FleetRollup.compute(
            groupName: "g", current: [kept], previous: [whole],
            staleComparable: FleetRollup.staleComparable(pairs),
            macsComparable: scope.macs, securityComparable: scope.security)
        for key in ["devices", "stale", "fileVault", "sip", "firewall", "gatekeeper", "osCurrent",
                    "securityScore"] {
            XCTAssertNil(rollup.metrics.first { $0.key == key }?.previous, key)
        }
        XCTAssertNotNil(rollup.metrics.first { $0.key == "patch" }?.previous,
                        "patch counts the whole fleet either way")
    }

    func testARollupOfScopedAndUnscopedWorkspacesSaysItMixesTwoBases() {
        let kept = day("2026-12-02", scope: Self.out)
        let whole = day("2026-12-02")
        XCTAssertEqual(
            FleetRollup.mixedScopeNote([kept, whole, whole]),
            "mixed basis: 1 of 3 workspaces leave unmanaged devices out")
        XCTAssertNil(FleetRollup.mixedScopeNote([whole, whole]))
        XCTAssertNil(FleetRollup.mixedScopeNote([kept, kept]))
        let csv = FleetReportEmitter.csv(
            for: FleetRollup.compute(groupName: "g", current: [kept, whole], previous: []))
        XCTAssertTrue(csv.contains("Note: mixed basis: 1 of 2 workspaces"), csv)
        XCTAssertFalse(FleetReportEmitter.csv(
            for: FleetRollup.compute(groupName: "g", current: [whole], previous: []))
            .contains("Note:"))
    }

    func testASecurityShareOnAWholeFleetDayIsWeightedByEveryMac() throws {
        let wholeFleet = day("2026-12-02", scope: Self.wholeSecurity, devices: 90)  // 4 left out
        let other = day("2026-12-02", devices: 10)
        let weighted = try XCTUnwrap(
            FleetRollup.deviceWeighted([wholeFleet, other], \.fileVaultPct, reach: .security))
        XCTAssertEqual(weighted, 90, accuracy: 0.0001)
        // Different shares make the weight visible: 94 weighs 94 Macs, not 90.
        let low = DailySummary(
            date: "2026-12-02", totalDevices: 90, fileVaultPct: 50, compliancePct: nil,
            staleCount: nil, osCurrentPct: nil, crowdstrikePct: nil, patchPct: nil,
            source: "jamf-cli", fleetScope: Self.wholeSecurity)
        let high = DailySummary(
            date: "2026-12-02", totalDevices: 6, fileVaultPct: 100, compliancePct: nil,
            staleCount: nil, osCurrentPct: nil, crowdstrikePct: nil, patchPct: nil,
            source: "jamf-cli")
        let mixed = try XCTUnwrap(
            FleetRollup.deviceWeighted([low, high], \.fileVaultPct, reach: .security))
        XCTAssertEqual(mixed, (50.0 * 94 + 100.0 * 6) / 100, accuracy: 0.0001)
        XCTAssertEqual(
            try XCTUnwrap(FleetRollup.deviceWeighted([low, high], \.fileVaultPct, reach: .macs)),
            (50.0 * 90 + 100.0 * 6) / 96, accuracy: 0.0001, "the weight is the Macs, as the reach says")
    }

    // MARK: Present

    func testPresentKeepsTheMarker() {
        let kept = day("2026-12-02", scope: Self.out)
        XCTAssertEqual(kept.forPresenting().fleetScope, Self.out)
    }
}
