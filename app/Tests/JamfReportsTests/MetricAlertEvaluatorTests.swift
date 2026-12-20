import XCTest
@testable import JamfReports

/// 2.6 "trust trio" #1 — metric-threshold webhook alerting. The evaluator is
/// pure; these tests exercise the comparison logic, absent-data guards, and the
/// `AlertsConfig` / `AlertRule` decode.
final class MetricAlertEvaluatorTests: XCTestCase {

    // MARK: - Fixtures

    /// A summary with all optional metrics nil, so each test sets only the
    /// field it exercises. Memberwise init IS in declaration order.
    private func summary(
        date: String = "2026-07-06",
        totalDevices: Int = 600,
        fileVaultPct: Double? = nil,
        compliancePct: Double? = nil,
        staleCount: Int? = nil,
        osCurrentPct: Double? = nil,
        patchPct: Double? = nil,
        securityScore: Double? = nil,
        actionItemsP0: Int? = nil,
        complianceIsProxy: Bool? = nil,
        patchPctBasis: String? = nil
    ) -> DailySummary {
        DailySummary(
            date: date,
            totalDevices: totalDevices,
            fileVaultPct: fileVaultPct,
            compliancePct: compliancePct,
            staleCount: staleCount,
            osCurrentPct: osCurrentPct,
            crowdstrikePct: nil,
            patchPct: patchPct,
            source: "test",
            securityScore: securityScore,
            actionItemsP0: actionItemsP0,
            complianceIsProxy: complianceIsProxy,
            patchPctBasis: patchPctBasis
        )
    }

    private func rule(
        _ metric: String, _ when: String, _ threshold: Double, lookback: Int? = nil
    ) -> AlertRule {
        AlertRule(metric: metric, when: when, threshold: threshold, lookbackDays: lookback)
    }

    // MARK: - below / above

    func testBelowFiresWhenUnderThreshold() {
        let hits = MetricAlertEvaluator.evaluate(
            rules: [rule("filevault_pct", "below", 90)],
            current: summary(fileVaultPct: 87.2), prior: nil
        )
        XCTAssertEqual(hits.count, 1)
        XCTAssertEqual(hits.first?.metricLabel, "FileVault")
        XCTAssertTrue(hits.first?.message.contains("87.2%") ?? false)
        XCTAssertTrue(hits.first?.message.contains("below threshold 90") ?? false)
    }

    func testBelowDoesNotFireAtOrAboveThreshold() {
        let atThreshold = MetricAlertEvaluator.evaluate(
            rules: [rule("filevault_pct", "below", 90)],
            current: summary(fileVaultPct: 90), prior: nil
        )
        XCTAssertTrue(atThreshold.isEmpty, "equal is not below")
        let above = MetricAlertEvaluator.evaluate(
            rules: [rule("filevault_pct", "below", 90)],
            current: summary(fileVaultPct: 95), prior: nil
        )
        XCTAssertTrue(above.isEmpty)
    }

    func testAboveFiresWhenOverThreshold() {
        let hits = MetricAlertEvaluator.evaluate(
            rules: [rule("stale_count", "above", 50)],
            current: summary(staleCount: 73), prior: nil
        )
        XCTAssertEqual(hits.count, 1)
        XCTAssertEqual(hits.first?.metricLabel, "Stale devices")
        XCTAssertTrue(hits.first?.message.contains("above threshold 50") ?? false)
    }

    func testAboveDoesNotFireAtOrBelowThreshold() {
        let hits = MetricAlertEvaluator.evaluate(
            rules: [rule("stale_count", "above", 50)],
            current: summary(staleCount: 50), prior: nil
        )
        XCTAssertTrue(hits.isEmpty, "equal is not above")
    }

    // MARK: - drops_more_than

    func testDropsMoreThanFiresOnLargeDrop() {
        let current = summary(date: "2026-07-06", patchPct: 31.8)
        let prior = summary(date: "2026-06-29", patchPct: 37.1)
        let hits = MetricAlertEvaluator.evaluate(
            rules: [rule("patch_pct", "drops_more_than", 5, lookback: 7)],
            current: current, prior: prior
        )
        XCTAssertEqual(hits.count, 1)
        XCTAssertEqual(hits.first?.prior, 37.1)
        let message = hits.first?.message ?? ""
        XCTAssertTrue(message.contains("dropped 5.3pp"), message)
        XCTAssertTrue(message.contains("2026-06-29"), message)
        XCTAssertTrue(message.contains("(37.1%)"), message)
    }

    func testDropsMoreThanDoesNotFireOnRise() {
        let current = summary(patchPct: 40)
        let prior = summary(date: "2026-06-29", patchPct: 30)
        let hits = MetricAlertEvaluator.evaluate(
            rules: [rule("patch_pct", "drops_more_than", 5)],
            current: current, prior: prior
        )
        XCTAssertTrue(hits.isEmpty, "a rise is not a drop")
    }

    func testDropsMoreThanDoesNotFireOnSmallDrop() {
        let current = summary(patchPct: 35)
        let prior = summary(date: "2026-06-29", patchPct: 37)
        let hits = MetricAlertEvaluator.evaluate(
            rules: [rule("patch_pct", "drops_more_than", 5)],
            current: current, prior: prior
        )
        XCTAssertTrue(hits.isEmpty, "2pp drop does not exceed 5pp threshold")
    }

    func testDropsMoreThanNeverFiresWithoutPrior() {
        let hits = MetricAlertEvaluator.evaluate(
            rules: [rule("patch_pct", "drops_more_than", 5)],
            current: summary(patchPct: 10), prior: nil
        )
        XCTAssertTrue(hits.isEmpty, "no prior → absent history is not an alert")
    }

    func testDropsMoreThanNeverFiresWhenPriorMetricIsNil() {
        let current = summary(patchPct: 10)
        let prior = summary(date: "2026-06-29", patchPct: nil)
        let hits = MetricAlertEvaluator.evaluate(
            rules: [rule("patch_pct", "drops_more_than", 5)],
            current: current, prior: prior
        )
        XCTAssertTrue(hits.isEmpty)
    }

    // MARK: - compliance_pct measurement-basis guard

    func testCompliancePctDropDoesNotFireAcrossBasisChange() {
        // Proxy (~96%) → real mSCP (~67%): a 29pp "drop" that is a scale change,
        // not a regression. Must not fire even though it exceeds the threshold.
        let current = summary(date: "2026-07-06", compliancePct: 67, complianceIsProxy: false)
        let prior = summary(date: "2026-06-29", compliancePct: 96, complianceIsProxy: true)
        let hits = MetricAlertEvaluator.evaluate(
            rules: [rule("compliance_pct", "drops_more_than", 5, lookback: 7)],
            current: current, prior: prior
        )
        XCTAssertTrue(hits.isEmpty, "proxy→real basis change is not a comparable drop")
    }

    func testCompliancePctDropFiresWhenBasisUnchanged() {
        let current = summary(date: "2026-07-06", compliancePct: 60, complianceIsProxy: false)
        let prior = summary(date: "2026-06-29", compliancePct: 90, complianceIsProxy: false)
        let hits = MetricAlertEvaluator.evaluate(
            rules: [rule("compliance_pct", "drops_more_than", 5)],
            current: current, prior: prior
        )
        XCTAssertEqual(hits.count, 1, "same-basis real drop still fires")
    }

    func testCompliancePctDropFiresWhenBasisNilOnBoth() {
        let current = summary(date: "2026-07-06", compliancePct: 60)
        let prior = summary(date: "2026-06-29", compliancePct: 90)
        let hits = MetricAlertEvaluator.evaluate(
            rules: [rule("compliance_pct", "drops_more_than", 5)],
            current: current, prior: prior
        )
        XCTAssertEqual(hits.count, 1, "absent basis on both sides is unchanged — still fires")
    }

    // MARK: - patch_pct definition guard (epic #207 C1)

    func testPatchPctDropDoesNotFireAcrossADefinitionChange() {
        // The per-title mean read 80; the device-weighted figure for the same fleet reads
        // 60. A 20pp "drop" from the first Mac to be collected after the upgrade is the
        // new definition, not a regression.
        let current = summary(date: "2026-07-06", patchPct: 60, patchPctBasis: "device")
        let prior = summary(date: "2026-06-29", patchPct: 80)
        let hits = MetricAlertEvaluator.evaluate(
            rules: [rule("patch_pct", "drops_more_than", 5, lookback: 7)],
            current: current, prior: prior
        )
        XCTAssertTrue(hits.isEmpty, "per-title → device-weighted is not a comparable drop")
    }

    func testPatchPctDropFiresWhenBothAreDeviceWeighted() {
        let current = summary(date: "2026-07-06", patchPct: 60, patchPctBasis: "device")
        let prior = summary(date: "2026-06-29", patchPct: 80, patchPctBasis: "device")
        let hits = MetricAlertEvaluator.evaluate(
            rules: [rule("patch_pct", "drops_more_than", 5)],
            current: current, prior: prior
        )
        XCTAssertEqual(hits.count, 1, "a real drop on one definition still fires")
    }

    func testPatchPctDropFiresWhenNeitherRecordsABasis() {
        let current = summary(date: "2026-07-06", patchPct: 60)
        let prior = summary(date: "2026-06-29", patchPct: 80)
        let hits = MetricAlertEvaluator.evaluate(
            rules: [rule("patch_pct", "drops_more_than", 5)],
            current: current, prior: prior
        )
        XCTAssertEqual(hits.count, 1, "absent basis on both sides is unchanged — still fires")
    }

    /// A threshold rule reads one summary, so a definition change cannot mislead it, and
    /// another metric's drop is not held back by the patch definition.
    func testDefinitionChangeOnlyHoldsBackThePatchDropRule() {
        let current = summary(
            date: "2026-07-06", fileVaultPct: 70, patchPct: 60, patchPctBasis: "device")
        let prior = summary(date: "2026-06-29", fileVaultPct: 90, patchPct: 80)
        let hits = MetricAlertEvaluator.evaluate(
            rules: [rule("patch_pct", "below", 70),
                    rule("filevault_pct", "drops_more_than", 5)],
            current: current, prior: prior
        )
        XCTAssertEqual(hits.map(\.metricLabel), ["Patch", "FileVault"])
    }

    // MARK: - dedup key stability

    func testDedupKeyIsStablePerRuleAndDistinctAcrossRules() throws {
        // Same rule tripping on different values → same key (per-day dedup holds).
        let a = try XCTUnwrap(MetricAlertEvaluator.evaluate(
            rules: [rule("filevault_pct", "below", 90)],
            current: summary(fileVaultPct: 80), prior: nil
        ).first)
        let b = try XCTUnwrap(MetricAlertEvaluator.evaluate(
            rules: [rule("filevault_pct", "below", 90)],
            current: summary(fileVaultPct: 70), prior: nil
        ).first)
        let other = try XCTUnwrap(MetricAlertEvaluator.evaluate(
            rules: [rule("stale_count", "above", 50)],
            current: summary(staleCount: 60), prior: nil
        ).first)
        XCTAssertEqual(
            MetricAlertEvaluator.dedupKey(for: a),
            MetricAlertEvaluator.dedupKey(for: b),
            "the same rule tripping on different values keys the same"
        )
        XCTAssertNotEqual(
            MetricAlertEvaluator.dedupKey(for: a),
            MetricAlertEvaluator.dedupKey(for: other),
            "different rules key differently"
        )
    }

    // MARK: - absent-data guard

    func testNilCurrentMetricNeverFires() {
        let below = MetricAlertEvaluator.evaluate(
            rules: [rule("compliance_pct", "below", 90)],
            current: summary(compliancePct: nil), prior: nil
        )
        XCTAssertTrue(below.isEmpty, "absent metric is not an alert")
        let above = MetricAlertEvaluator.evaluate(
            rules: [rule("security_score", "above", 10)],
            current: summary(securityScore: nil), prior: nil
        )
        XCTAssertTrue(above.isEmpty)
    }

    // MARK: - Int-metric bridge

    func testIntMetricEvaluatesViaDoubleBridge() {
        let hits = MetricAlertEvaluator.evaluate(
            rules: [rule("action_items_p0", "above", 20)],
            current: summary(actionItemsP0: 25), prior: nil
        )
        XCTAssertEqual(hits.count, 1)
        XCTAssertEqual(hits.first?.current, 25)
        XCTAssertTrue(hits.first?.message.contains("25 —") ?? false,
                      "count metric has no percent sign")
    }

    func testTotalDevicesMetricAlwaysHasValue() {
        let hits = MetricAlertEvaluator.evaluate(
            rules: [rule("total_devices", "below", 500)],
            current: summary(totalDevices: 400), prior: nil
        )
        XCTAssertEqual(hits.first?.current, 400)
    }

    // MARK: - Multiple rules

    func testMultipleRulesProduceOneHitEach() {
        let hits = MetricAlertEvaluator.evaluate(
            rules: [
                rule("filevault_pct", "below", 90),
                rule("stale_count", "above", 50),
                rule("sip_pct", "below", 100),  // nil metric → no fire
            ],
            current: summary(fileVaultPct: 80, staleCount: 60), prior: nil
        )
        XCTAssertEqual(hits.count, 2)
        XCTAssertEqual(hits.map { $0.metricLabel }, ["FileVault", "Stale devices"])
    }

    // MARK: - AlertsConfig / AlertRule decode + resolvedRules

    func testResolvedRulesDropsMalformedRules() {
        let config = AlertsConfig(
            enabled: true,
            rules: [
                AlertRule(metric: "filevault_pct", when: "below", threshold: 90),
                AlertRule(metric: nil, when: "below", threshold: 90),          // no metric
                AlertRule(metric: "bogus_metric", when: "below", threshold: 90), // unknown metric
                AlertRule(metric: "patch_pct", when: "sideways", threshold: 5),  // unknown op
                AlertRule(metric: "sip_pct", when: "above", threshold: nil),     // no threshold
            ]
        )
        let resolved = config.resolvedRules
        XCTAssertEqual(resolved.count, 1)
        XCTAssertEqual(resolved.first?.metric, "filevault_pct")
    }

    func testAlertsConfigDecodesFromJSON() throws {
        let json = """
        {
          "enabled": true,
          "rules": [
            {"metric": "filevault_pct", "when": "below", "threshold": 90},
            {"metric": "patch_pct", "when": "drops_more_than", "threshold": 5, "lookback_days": 14}
          ]
        }
        """
        let config = try JSONDecoder().decode(AlertsConfig.self, from: Data(json.utf8))
        XCTAssertTrue(config.isEnabled)
        let rules = try XCTUnwrap(config.rules)
        XCTAssertEqual(rules.count, 2)
        XCTAssertEqual(rules[0].metric, "filevault_pct")
        XCTAssertEqual(rules[0].resolvedComparison, .below)
        XCTAssertEqual(rules[0].resolvedLookbackDays, 7, "default lookback when key absent")
        XCTAssertEqual(rules[1].resolvedComparison, .dropsMoreThan)
        XCTAssertEqual(rules[1].resolvedLookbackDays, 14, "lookback_days coding key")
    }

    func testAlertsConfigDisabledByDefault() {
        XCTAssertFalse(AlertsConfig().isEnabled)
        XCTAssertTrue(AlertsConfig().resolvedRules.isEmpty)
    }

    // MARK: - Tolerant threshold decode (YAMLCodec has no float branch)

    /// Decode one `AlertRule` from a JSON payload where `threshold` takes the
    /// given raw shape (a number token or a quoted string). Mirrors how the YAML
    /// path hands JSONDecoder a number for integer scalars and a STRING for
    /// fractional scalars.
    private func decodeRule(thresholdRaw: String) throws -> AlertRule {
        let json = """
        {"metric": "filevault_pct", "when": "below", "threshold": \(thresholdRaw)}
        """
        return try JSONDecoder().decode(AlertRule.self, from: Data(json.utf8))
    }

    func testThresholdDecodesFromIntegerNumber() throws {
        let rule = try decodeRule(thresholdRaw: "90")
        XCTAssertEqual(rule.threshold, 90)
    }

    func testThresholdDecodesFromFractionalNumber() throws {
        let rule = try decodeRule(thresholdRaw: "90.5")
        XCTAssertEqual(rule.threshold, 90.5)
    }

    /// The load-bearing case: a fractional YAML scalar reaches JSONDecoder as the
    /// STRING "90.5" (YAMLCodec has only an Int branch). Must NOT throw.
    func testThresholdDecodesFromFractionalString() throws {
        let rule = try decodeRule(thresholdRaw: "\"90.5\"")
        XCTAssertEqual(rule.threshold, 90.5)
    }

    func testGarbageThresholdStringDegradesToNilAndRuleDrops() throws {
        let rule = try decodeRule(thresholdRaw: "\"garbage\"")
        XCTAssertNil(rule.threshold, "unparseable threshold degrades to nil, never throws")
        let config = AlertsConfig(enabled: true, rules: [rule])
        XCTAssertTrue(config.resolvedRules.isEmpty)
    }

    func testNaNThresholdStringDroppedByResolvedRules() throws {
        // "nan" parses to a Double, but a non-finite threshold is rejected.
        let rule = try decodeRule(thresholdRaw: "\"nan\"")
        XCTAssertEqual(rule.threshold?.isNaN, true)
        let config = AlertsConfig(enabled: true, rules: [rule])
        XCTAssertTrue(config.resolvedRules.isEmpty, "non-finite threshold is dropped")
    }

    func testInfiniteThresholdStringDroppedByResolvedRules() throws {
        let rule = try decodeRule(thresholdRaw: "\"inf\"")
        XCTAssertEqual(rule.threshold?.isInfinite, true)
        let config = AlertsConfig(enabled: true, rules: [rule])
        XCTAssertTrue(config.resolvedRules.isEmpty)
    }

    func testNegativeThresholdDroppedByResolvedRules() {
        let config = AlertsConfig(
            enabled: true,
            rules: [AlertRule(metric: "filevault_pct", when: "below", threshold: -5)]
        )
        XCTAssertTrue(config.resolvedRules.isEmpty, "negative threshold is meaningless")
    }

    /// A drop rule compares against a day at least `lookback_days` back, so a value below 1 puts
    /// the cutoff on today or later and the rule would compare against yesterday. It resolves to
    /// no rule instead, as does one past the year of history the app keeps; `below` and `above`
    /// have no lookback and keep resolving whatever the key says.
    func testADropRuleWithALookbackOutsideOneToTenYearsResolvesToNoRule() {
        func resolved(_ when: String, _ lookback: Int?) -> Int {
            AlertsConfig(enabled: true, rules: [AlertRule(
                metric: "patch_pct", when: when, threshold: 5, lookbackDays: lookback)])
                .resolvedRules.count
        }
        for kept in [nil, 1, 7, 3650] {
            XCTAssertEqual(resolved("drops_more_than", kept), 1, "\(String(describing: kept))")
        }
        for dropped in [0, -30, 3651, 100_000] {
            XCTAssertEqual(resolved("drops_more_than", dropped), 0, "\(dropped)")
        }
        for stray in [-1, 0, 100_000] {
            XCTAssertEqual(resolved("below", stray), 1, "below ignores the key: \(stray)")
        }
    }

    func testLookbackDaysDecodesFromQuotedString() throws {
        let json = """
        {"metric": "patch_pct", "when": "drops_more_than",
         "threshold": 5, "lookback_days": "14"}
        """
        let rule = try JSONDecoder().decode(AlertRule.self, from: Data(json.utf8))
        XCTAssertEqual(rule.resolvedLookbackDays, 14, "quoted lookback parses, not throws")
    }

    /// THE key regression: anything malformed inside the alerts block must never
    /// throw out of the WHOLE config decode. A nested object where a threshold
    /// scalar was expected degrades the rule to all-nil; the config still decodes
    /// and the rule is dropped.
    func testMalformedAlertsBlockDoesNotThrowWholeConfig() throws {
        let json = """
        {
          "enabled": true,
          "rules": [
            {"metric": "filevault_pct", "when": "below", "threshold": {"nested": true}},
            {"threshold": "90.5"}
          ]
        }
        """
        let config = try JSONDecoder().decode(AlertsConfig.self, from: Data(json.utf8))
        XCTAssertTrue(config.isEnabled)
        // First rule: threshold was an object → nil; metric/when present but
        // threshold nil → dropped. Second rule: no metric/when → dropped.
        XCTAssertTrue(config.resolvedRules.isEmpty)
    }

    // MARK: - End-to-end through YAMLCodec + ConfigDecoder

    /// A real config.yaml string with a fractional threshold decodes end-to-end
    /// (YAMLCodec → JSON → ConfigDecoder) into one usable resolved rule. This is
    /// the exact path that aborted every collect/generate before the tolerant
    /// decode — YAMLCodec renders `90.5` as the string "90.5".
    func testFractionalThresholdDecodesThroughYAMLPath() throws {
        let yaml = """
        alerts:
          enabled: true
          rules:
            - {metric: "filevault_pct", when: "below", threshold: 90.5}
        """
        let config = try ConfigLoader.loadFromString(yaml)
        let alerts = try XCTUnwrap(config.alerts)
        XCTAssertTrue(alerts.isEnabled)
        let resolved = alerts.resolvedRules
        XCTAssertEqual(resolved.count, 1)
        XCTAssertEqual(resolved.first?.threshold, 90.5)
        XCTAssertEqual(resolved.first?.resolvedComparison, .below)
    }

    // MARK: - Oversized thresholds and values

    /// `Int(1e19)` traps, so a whole-number Double outside Int's range must format as text.
    func testTrimDoesNotTrapOutsideIntRange() {
        XCTAssertEqual(MetricAlertEvaluator.trim(90), "90")
        XCTAssertEqual(MetricAlertEvaluator.trim(90.25), "90.2")
        XCTAssertEqual(MetricAlertEvaluator.trim(1e19), "10000000000000000000.0")
        XCTAssertEqual(MetricAlertEvaluator.trim(-1e30), "-1000000000000000019884624838656.0")
        XCTAssertEqual(MetricAlertEvaluator.trim(.infinity), "inf")
        XCTAssertEqual(MetricAlertEvaluator.trim(.nan), "nan")
    }

    func testHugeSummaryValueFormatsInsteadOfTrapping() {
        let hits = MetricAlertEvaluator.evaluate(
            rules: [rule("filevault_pct", "above", 90)],
            current: summary(fileVaultPct: 1e30), prior: nil
        )
        XCTAssertEqual(hits.count, 1)
        XCTAssertTrue(hits.first?.message.contains("above threshold 90") ?? false)
    }

    func testHugeDropFormatsInsteadOfTrapping() {
        let hits = MetricAlertEvaluator.evaluate(
            rules: [rule("filevault_pct", "drops_more_than", 5)],
            current: summary(fileVaultPct: 80), prior: summary(fileVaultPct: 1e30)
        )
        XCTAssertEqual(hits.count, 1)
    }

    func testThresholdAboveTheBoundIsDroppedByResolvedRules() {
        let bound = AlertRule.maxThreshold
        let config = AlertsConfig(enabled: true, rules: [
            AlertRule(metric: "filevault_pct", when: "below", threshold: 1e19),
            AlertRule(metric: "stale_count", when: "above", threshold: bound + 1),
            AlertRule(metric: "stale_count", when: "above", threshold: bound),
        ])
        XCTAssertEqual(config.resolvedRules.map(\.threshold), [bound])
    }

    func testHugeThresholdInYAMLIsDroppedAndDoctorNamesIt() throws {
        let yaml = """
        alerts:
          enabled: true
          rules:
            - metric: filevault_pct
              when: below
              threshold: 1e19
        """
        let alerts = try XCTUnwrap(ConfigLoader.loadFromString(yaml).alerts)
        XCTAssertEqual(alerts.rules?.first?.threshold, 1e19)
        XCTAssertTrue(alerts.resolvedRules.isEmpty)
        let rows = ConfigDoctorService.evaluate(
            config: try ConfigLoader.loadFromString(yaml), parseError: nil,
            eaCoverageNames: []
        )
        let row = try XCTUnwrap(rows.first { $0.id == "alerts.rule.0" })
        XCTAssertEqual(row.severity, .fail)
        XCTAssertTrue(row.detail.contains("above 1000000000"), row.detail)
    }

    // MARK: - C3 skip logging (never fires, stays deterministic)

    func testAbsentResolvedMetricStillReturnsNoHitsDeterministically() {
        // Metric is a valid key but nil in the summary → no hit, logged once.
        // (The log side effect is fire-and-forget; we assert determinism here.)
        let rules = [rule("compliance_pct", "below", 90)]
        let current = summary(compliancePct: nil)
        let first = MetricAlertEvaluator.evaluate(rules: rules, current: current, prior: nil)
        let second = MetricAlertEvaluator.evaluate(rules: rules, current: current, prior: nil)
        XCTAssertTrue(first.isEmpty)
        XCTAssertEqual(first, second, "evaluate is deterministic regardless of the skip log")
    }

    // MARK: - Server credentials

    private let now = Date.testNoon

    private func credentialSummary(_ entries: [String: (Int, String)]) -> DailySummary {
        let map = entries.mapValues { days, _ in
            CredentialExpiryEntry(
                expires: ISO8601Time.string(now.addingTimeInterval(Double(days) * 86_400)),
                asOf: "2026-06-15")
        }
        return DailySummary(
            date: "2026-06-15", totalDevices: 5, fileVaultPct: nil, compliancePct: nil,
            staleCount: nil, osCurrentPct: nil, crowdstrikePct: nil, patchPct: nil,
            source: "test", serverCredentialExpiries: map)
    }

    private let below45 = AlertRule(
        metric: "server_credential_days_left", when: "below", threshold: 45)

    func testAnExpiredCredentialPastTheRetentionWindowIsSkipped() {
        let rule = AlertRule(metric: "server_credential_days_left", when: "below", threshold: 0)
        func states(_ days: Int) -> [String?] {
            MetricAlertEvaluator.evaluateCredentials(
                rules: [rule], current: credentialSummary(["ca": (days, "")]), now: now)
                .map(\.credentialState)
        }
        XCTAssertEqual(states(-60), ["expired"])
        XCTAssertTrue(states(-61).isEmpty, "the ledger forgets it at 61, so evaluation stops")
    }

    func testAPlantedCredentialMapIsReducedToTheKeysTheWriterMakes() {
        var entries: [String: (Int, String)] = ["ca": (5, ""), "junk": (5, ""),
                                                "ade:bad id": (5, ""), "ade:": (5, "")]
        for index in 0..<500 { entries["ade:\(index)"] = (5, "") }
        let hits = MetricAlertEvaluator.evaluateCredentials(
            rules: [below45], current: credentialSummary(entries), now: now)
        XCTAssertLessThanOrEqual(hits.count, ReportEngine.maxADEInstances + 1)
        XCTAssertTrue(hits.allSatisfy {
            $0.credentialKey == "ca" || $0.credentialKey?.hasPrefix("ade:") == true })
        XCTAssertFalse(hits.contains { $0.credentialKey == "junk" || $0.credentialKey == "ade:bad id" })
    }

    func testAVolumePurchasingTokenHitsWithItsKindAndNoName() {
        let hits = MetricAlertEvaluator.evaluateCredentials(
            rules: [below45], current: credentialSummary(["vpp:3": (10, "")]), now: now)
        XCTAssertEqual(hits.map(\.credentialKey), ["vpp:3"])
        XCTAssertTrue(hits[0].message.hasPrefix("Volume purchasing token expires in 10 days ("),
                      hits[0].message)
    }

    func testTwentyADETokensDoNotCrowdOutAVolumePurchasingToken() {
        var entries: [String: (Int, String)] = ["vpp:1": (5, "")]
        for index in 0..<ReportEngine.maxADEInstances { entries["ade:\(index)"] = (5, "") }
        let hits = MetricAlertEvaluator.evaluateCredentials(
            rules: [below45], current: credentialSummary(entries), now: now)
        XCTAssertTrue(hits.contains { $0.credentialKey == "vpp:1" })
        XCTAssertEqual(hits.count, ReportEngine.maxADEInstances + 1)
    }

    func testACredentialInsideTheThresholdHitsOnceWithItsKeyAndState() {
        let hits = MetricAlertEvaluator.evaluateCredentials(
            rules: [below45], current: credentialSummary(["ca": (40, ""), "ade:1": (90, "")]),
            now: now)
        XCTAssertEqual(hits.count, 1)
        XCTAssertEqual(hits[0].credentialKey, "ca")
        XCTAssertEqual(hits[0].credentialState, "hit")
        XCTAssertEqual(hits[0].ruleDescription, "below 45")
        XCTAssertTrue(hits[0].message.hasPrefix("Built-in CA expires in 40 days ("), hits[0].message)
        XCTAssertEqual(hits[0].current, 40)
    }

    func testAnExpiredCredentialHitsAsExpiredWhateverTheThreshold() {
        let rule = AlertRule(metric: "server_credential_days_left", when: "below", threshold: 0)
        let hits = MetricAlertEvaluator.evaluateCredentials(
            rules: [rule], current: credentialSummary(["ade:7": (-3, "")]), now: now)
        XCTAssertEqual(hits.map(\.credentialState), ["expired"])
        XCTAssertEqual(hits.first?.message, "ADE token expired 3 days ago", "kind only, no ID")
    }

    func testTwoRulesAndOneExpiredCredentialGiveOneExpiredLine() {
        let rules = [below45, AlertRule(
            metric: "server_credential_days_left", when: "below", threshold: 10)]
        let hits = MetricAlertEvaluator.evaluateCredentials(
            rules: rules, current: credentialSummary(["ca": (-3, "")]), now: now)
        XCTAssertEqual(hits.map(\.credentialState), ["expired"])
        // A live credential inside both thresholds still hits once per rule.
        let live = MetricAlertEvaluator.evaluateCredentials(
            rules: rules, current: credentialSummary(["ca": (5, "")]), now: now)
        XCTAssertEqual(live.map(\.credentialState), ["hit", "hit"])
    }

    func testTheKeyCarriesTheExpiryAndStateSoARenewalIsANewKey() {
        let old = MetricAlertEvaluator.evaluateCredentials(
            rules: [below45], current: credentialSummary(["ca": (40, "")]), now: now)[0]
        let renewed = MetricAlertEvaluator.evaluateCredentials(
            rules: [below45], current: credentialSummary(["ca": (41, "")]), now: now)[0]
        XCTAssertNotEqual(MetricAlertEvaluator.dedupKey(for: old),
                          MetricAlertEvaluator.dedupKey(for: renewed))
    }

    func testTheCredentialMetricNeverFiresThroughTheOrdinaryPath() {
        XCTAssertTrue(MetricAlertEvaluator.evaluate(
            rules: [below45], current: credentialSummary(["ca": (1, "")]), prior: nil).isEmpty)
        XCTAssertNil(AlertMetric.serverCredentialDaysLeft.value(in: credentialSummary([:])))
    }

    func testOnlyBelowIsAcceptedForTheCredentialMetric() throws {
        let rules = [
            AlertRule(metric: "server_credential_days_left", when: "above", threshold: 5),
            AlertRule(metric: "server_credential_days_left", when: "drops_more_than", threshold: 5),
            below45,
        ]
        XCTAssertEqual(AlertsConfig(enabled: true, rules: rules).resolvedRules, [below45])
        XCTAssertTrue(AlertMetric.serverCredentialDaysLeft.accepts(.below))
        XCTAssertTrue(AlertMetric.staleCount.accepts(.above))
    }

    func testNotificationCountIsAnOrdinaryCountMetric() {
        var current = credentialSummary([:])
        XCTAssertNil(AlertMetric.jamfProNotificationCount.value(in: current))
        current = DailySummary(
            date: "2026-06-15", totalDevices: 5, fileVaultPct: nil, compliancePct: nil,
            staleCount: nil, osCurrentPct: nil, crowdstrikePct: nil, patchPct: nil,
            source: "test", jamfProNotificationCount: 4)
        let rule = AlertRule(metric: "jamf_pro_notification_count", when: "above", threshold: 2)
        let hits = MetricAlertEvaluator.evaluate(rules: [rule], current: current, prior: nil)
        XCTAssertEqual(hits.count, 1)
        XCTAssertFalse(AlertMetric.jamfProNotificationCount.isPercentage)
    }

    /// The hero prints 2499 of 2500 as 99% (P1-6), but an alert judges the stored one-decimal
    /// value, 100.0, as before: "below 100" does not fire on it. The control, 2498 of 2500
    /// (99.9), fires, so the first assertion is not an evaluator that returns nothing.
    func testAlertJudgesTheStoredValueNotThePrintedOne() throws {
        func protect(_ met: Int) -> DailySummary {
            DailySummary(
                date: "2026-11-14", totalDevices: 5, fileVaultPct: nil, compliancePct: nil,
                staleCount: nil, osCurrentPct: nil, crowdstrikePct: nil, patchPct: nil,
                source: "test", protectMatched: .init(met: met, of: 2500))
        }
        let below100 = rule("protect_matched_pct", "below", 100)
        let newest = protect(2499)
        XCTAssertEqual(AlertMetric.protectMatchedPct.value(in: newest), 100)
        XCTAssertEqual(newest.protectMatched.map { PercentFormat.whole.text($0.pct ?? 0) }, "99%")
        XCTAssertTrue(MetricAlertEvaluator.evaluate(
            rules: [below100], current: newest, prior: nil).isEmpty)
        XCTAssertEqual(MetricAlertEvaluator.evaluate(
            rules: [below100], current: protect(2498), prior: nil).count, 1)
    }

    // MARK: - Levels drawn on Trends

    /// Only an enabled block's `below` and `above` rules on a figure Trends charts become a
    /// level; a drop rule has no fixed level and a figure Trends lacks has no chart.
    func testChartLevelsComeFromEnabledBelowAndAboveRulesOnly() {
        let rules = [
            AlertRule(metric: "filevault_pct", when: "below", threshold: 90),
            AlertRule(metric: "stale_count", when: "above", threshold: 25),
            AlertRule(metric: "patch_pct", when: "drops_more_than", threshold: 5),
            AlertRule(metric: "cve_pct", when: "below", threshold: 80),
        ]
        XCTAssertEqual(AlertLevel.levels(in: AlertsConfig(enabled: true, rules: rules)), [
            AlertLevel(metric: .fileVault, threshold: 90, isBelow: true),
            AlertLevel(metric: .stale, threshold: 25, isBelow: false),
        ])
        XCTAssertEqual(AlertLevel.levels(in: AlertsConfig(enabled: false, rules: rules)), [])
        XCTAssertEqual(AlertLevel.levels(in: nil), [])
    }

    /// A config.yaml that does not decode is reported as unreadable, not as "no levels"; a
    /// missing one is neither.
    func testLoadingLevelsSaysWhenConfigDoesNotDecode() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-levels-\(UUID().uuidString)", isDirectory: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
        defer {
            unsetenv("JRC_TEST_WORKSPACES_ROOT")
            try? FileManager.default.removeItem(at: root)
        }
        let profile = "jrc-levels-test"
        XCTAssertFalse(AlertLevel.load(profile: profile).unreadable, "no config.yaml")
        let ws = try XCTUnwrap(ProfileService.workspaceURL(for: profile))
        try FileManager.default.createDirectory(at: ws, withIntermediateDirectories: true)
        let url = ws.appendingPathComponent("config.yaml")
        try "alerts: [unclosed\n  : {".write(to: url, atomically: true, encoding: .utf8)
        let broken = AlertLevel.load(profile: profile)
        XCTAssertTrue(broken.unreadable)
        XCTAssertEqual(broken.levels, [])
        try "alerts:\n  enabled: true\n  rules:\n    - metric: filevault_pct\n      when: below\n      threshold: 90\n"
            .write(to: url, atomically: true, encoding: .utf8)
        let ok = AlertLevel.load(profile: profile)
        XCTAssertFalse(ok.unreadable)
        XCTAssertEqual(ok.levels, [AlertLevel(metric: .fileVault, threshold: 90, isBelow: true)])
        // A link that leads nowhere is a config that does not load, not an absent one.
        try FileManager.default.removeItem(at: url)
        try FileManager.default.createSymbolicLink(
            at: url, withDestinationURL: ws.appendingPathComponent("nowhere.yaml"))
        XCTAssertTrue(AlertLevel.load(profile: profile).unreadable, "a dangling link")
    }

    /// Each mapped Trends series reads the same figure the rule does.
    func testEveryMappedTrendMetricReadsTheAlertsFigure() {
        let share = MobileSummary.Share(met: 3, of: 4)
        let summary = DailySummary(
            date: "2026-11-01", totalDevices: 120, fileVaultPct: 91.5, compliancePct: 80,
            staleCount: 7, osCurrentPct: 64, crowdstrikePct: nil, patchPct: 77,
            source: "jamf-cli", securityScore: 83
        ).withEnvironment(
            products: nil, protect: nil,
            management: ManagementSummaryFigures(management: ManagementSummary(
                basis: ManagementSummary.definition, mdmProfileNotExpired: share,
                userApprovedMdm: share, automatedEnrollment: share, attested: share)))
        var read = Set<AlertMetric>()
        for metric in AlertMetric.allCases {
            guard let trend = metric.trendMetric, metric.value(in: summary) != nil else { continue }
            XCTAssertEqual(TrendStore.trendValue(trend, in: summary), metric.value(in: summary),
                           "\(metric.rawValue) and \(trend.rawValue) read different figures")
            read.insert(metric)
        }
        // The loop skips a key whose figure the day lacks, so name the four it must not skip.
        XCTAssertTrue(
            [.mdmProfileNotExpiredPct, .userApprovedMdmPct, .automatedEnrollmentPct, .attestedPct]
                .allSatisfy(read.contains), "\(read)")
    }
    /// A management share over one Mac that reads 0% names its base, and so does a drop; the
    /// dedup identity does not move with the count.
    func testAManagementAlertNamesTheMacsBehindTheShare() {
        func day(_ date: String, _ share: MobileSummary.Share) -> DailySummary {
            DailySummary(
                date: date, totalDevices: 120, fileVaultPct: 91.5, compliancePct: 80,
                staleCount: 7, osCurrentPct: 64, crowdstrikePct: nil, patchPct: 77,
                source: "jamf-cli", securityScore: 83
            ).withEnvironment(
                products: nil, protect: nil,
                management: ManagementSummaryFigures(management: ManagementSummary(
                    basis: ManagementSummary.definition, mdmProfileNotExpired: nil,
                    userApprovedMdm: share, automatedEnrollment: nil, attested: nil)))
        }
        let low = MetricAlertEvaluator.evaluate(
            rules: [rule("user_approved_mdm_pct", "below", 50)],
            current: day("2026-12-02", MobileSummary.Share(met: 0, of: 1)), prior: nil)
        XCTAssertEqual(low.map(\.message), [
            "0% \u{2014} below threshold 50 (0 of 1 reporting managed Mac)"])
        let drop = MetricAlertEvaluator.evaluate(
            rules: [rule("user_approved_mdm_pct", "drops_more_than", 5)],
            current: day("2026-12-02", MobileSummary.Share(met: 90, of: 100)),
            prior: day("2026-12-01", MobileSummary.Share(met: 99, of: 100)))
        XCTAssertEqual(drop.count, 1)
        XCTAssertTrue(drop[0].message.hasSuffix("(90 of 100 reporting managed Macs)"),
                      drop[0].message)
        XCTAssertEqual(low.map(MetricAlertEvaluator.dedupKey(for:)),
                       ["User-approved MDM|below 50"])
    }

    /// Every alert key whose figure is a stored share names the devices behind it, with the noun
    /// Trends prints for the same figure (`ShareNoun.forMetric`): one reader, `TrendStore.share`,
    /// so a key added to it is named here too.
    func testEveryAlertOverAStoredShareNamesItsBase() throws {
        let one = MobileSummary.Share(met: 0, of: 1)
        var mobile = MobileSummary(managed: 1, unmanaged: 0)
        mobile.osCurrent = one
        mobile.passcode = one
        mobile.supervised = one
        mobile.dataProtection = one
        let day = DailySummary(
            date: "2026-12-02", totalDevices: 1, fileVaultPct: nil, compliancePct: nil,
            staleCount: nil, osCurrentPct: nil, crowdstrikePct: nil, patchPct: nil,
            source: "test", mobile: mobile, protectMatched: one, securityCloudMatched: one)
        let expected: [String: String] = [
            "protect_matched_pct": "0 of 1 identified Jamf Protect computer",
            "security_cloud_matched_pct": "0 of 1 Security Cloud device with an inventory ID",
            "mobile_os_current_pct": "0 of 1 device with a listed version",
            "mobile_passcode_pct": "0 of 1 reporting device",
            "mobile_supervised_pct": "0 of 1 reporting managed device",
            "mobile_data_protection_pct": "0 of 1 reporting device",
        ]
        for (key, base) in expected {
            let hits = MetricAlertEvaluator.evaluate(
                rules: [rule(key, "below", 50)], current: day, prior: nil)
            XCTAssertEqual(hits.count, 1, key)
            XCTAssertTrue(hits.first?.message.hasSuffix("(\(base))") == true,
                          "\(key): \(hits.first?.message ?? "no hit")")
        }
        // The six keys above are every one that has a stored share here and a noun (the four
        // management keys are covered by the test beside this one).
        let named = AlertMetric.allCases.filter {
            $0.trendMetric.flatMap { TrendStore.share($0, in: day) } != nil
                && $0.trendMetric.flatMap(ShareNoun.forMetric) != nil
        }
        XCTAssertEqual(Set(named.map(\.rawValue)), Set(expected.keys))
    }

    // MARK: - Shared level comparison

    func testComparisonIsCrossedIsStrictAndSkipsDrops() {
        XCTAssertTrue(AlertRule.Comparison.below.isCrossed(89.9, level: 90))
        XCTAssertFalse(AlertRule.Comparison.below.isCrossed(90, level: 90))
        XCTAssertTrue(AlertRule.Comparison.above.isCrossed(5.1, level: 5))
        XCTAssertFalse(AlertRule.Comparison.above.isCrossed(5, level: 5))
        XCTAssertFalse(AlertRule.Comparison.dropsMoreThan.isCrossed(0, level: 90))
    }

    /// The extraction keeps results, messages and dedup keys as they were.
    func testHitsAndDedupKeysAfterTheComparisonExtraction() {
        let hits = MetricAlertEvaluator.evaluate(
            rules: [rule("filevault_pct", "below", 90), rule("stale_count", "above", 50),
                    rule("patch_pct", "below", 80)],
            current: summary(fileVaultPct: 87.2, staleCount: 73, patchPct: 80), prior: nil)
        XCTAssertEqual(hits.map(\.message), [
            "87.2% \u{2014} below threshold 90", "73 \u{2014} above threshold 50"])
        XCTAssertEqual(hits.map(MetricAlertEvaluator.dedupKey(for:)), [
            "FileVault|below 90", "Stale devices|above 50"])
    }
}
