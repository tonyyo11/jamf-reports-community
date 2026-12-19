import XCTest
@testable import JamfReports

/// v2.2.0 Phase 4: consolidated fleet rollup (device-weighted KPIs +
/// period-over-period deltas) and the CSV emitter.
final class FleetRollupTests: XCTestCase {

    private func summary(
        date: String, devices: Int, compliance: Double? = nil, stale: Int? = 0,
        security: Double? = nil, fileVault: Double? = nil,
        sip: Double? = nil, firewall: Double? = nil, gatekeeper: Double? = nil,
        scoreBasis: String? = nil
    ) -> DailySummary {
        DailySummary(
            date: date, totalDevices: devices, fileVaultPct: fileVault,
            compliancePct: compliance, staleCount: stale, osCurrentPct: nil,
            crowdstrikePct: nil, patchPct: nil,
            sipPct: sip, firewallPct: firewall, gatekeeperPct: gatekeeper,
            securityScore: security, securityScoreBasis: scoreBasis
        )
    }

    private func metric(_ rollup: FleetRollup, _ key: String) -> FleetRollup.Metric? {
        rollup.metrics.first { $0.key == key }
    }

    // MARK: - Aggregation

    func testDevicesAndStaleAreSummed() {
        let rollup = FleetRollup.compute(
            groupName: "Fleet",
            current: [
                summary(date: "2026-06-06", devices: 100, compliance: 90, stale: 10),
                summary(date: "2026-06-06", devices: 50, compliance: 50, stale: 5),
            ],
            previous: []
        )
        XCTAssertEqual(rollup.totalDevices, 150)
        XCTAssertEqual(rollup.profileCount, 2)
        XCTAssertEqual(metric(rollup, "devices")?.value, 150)
        XCTAssertEqual(metric(rollup, "stale")?.value, 15)
    }

    func testStaleSkipsUnmeasuredContributors() {
        // One profile measured stale, one with stale unmeasured (nil): the sum is
        // the measured value only, NOT measured + 0.
        let rollup = FleetRollup.compute(
            groupName: "Fleet",
            current: [
                summary(date: "2026-06-06", devices: 100, compliance: 90, stale: 12),
                summary(date: "2026-06-06", devices: 50, compliance: 80, stale: nil),
            ],
            previous: []
        )
        XCTAssertEqual(metric(rollup, "stale")?.value, 12)
    }

    func testStaleNilWhenNoProfileMeasuresIt() {
        let rollup = FleetRollup.compute(
            groupName: "Fleet",
            current: [summary(date: "2026-06-06", devices: 100, compliance: 90, stale: nil)],
            previous: []
        )
        XCTAssertNil(metric(rollup, "stale")?.value)
    }

    func testStaleNilToMeasuredFlipDoesNotFabricateDelta() {
        // Previous period: stale unmeasured (nil). Current: measured. The delta
        // must be nil (no phantom "improvement" from a coerced 0).
        let rollup = FleetRollup.compute(
            groupName: "Fleet",
            current: [summary(date: "2026-06-06", devices: 100, compliance: 90, stale: 8)],
            previous: [summary(date: "2026-05-30", devices: 100, compliance: 88, stale: nil)]
        )
        XCTAssertEqual(metric(rollup, "stale")?.value, 8)
        XCTAssertNil(metric(rollup, "stale")?.previous)
        XCTAssertNil(metric(rollup, "stale")?.delta)
    }

    func testFileVaultIsDeviceWeightedNotSimpleMean() throws {
        // 1000@90% + 10@50% → weighted ≈ 89.6%, NOT the 70% simple mean.
        let rollup = FleetRollup.compute(
            groupName: "Fleet",
            current: [
                summary(date: "2026-06-06", devices: 1000, fileVault: 90),
                summary(date: "2026-06-06", devices: 10, fileVault: 50),
            ],
            previous: []
        )
        let fileVault = try XCTUnwrap(metric(rollup, "fileVault")?.value)
        // Precomputed as explicit Double — inline mixed-literal arithmetic in
        // XCTAssertEqual trips the Swift 6.1 type-checker (CI gate).
        let weightedSum = 90.0 * 1000.0 + 50.0 * 10.0
        let expected = weightedSum / 1010.0
        XCTAssertEqual(fileVault, expected, accuracy: 0.01)
    }

    func testPercentMetricNilWhenNoProfileReportsIt() {
        let rollup = FleetRollup.compute(
            groupName: "Fleet",
            current: [summary(date: "2026-06-06", devices: 100, fileVault: nil)],
            previous: []
        )
        XCTAssertNil(metric(rollup, "fileVault")?.value)
    }

    // MARK: - Universal metric set (2.4.0)

    func testUniversalMetricSetDropsComplianceAddsControls() {
        // Compliance is baseline-dependent (NIST vs CIS aren't comparable) so it
        // is no longer blended into the universal fleet aggregate; SIP / Firewall /
        // Gatekeeper are universal controls and now are.
        let rollup = FleetRollup.compute(
            groupName: "Fleet",
            current: [summary(date: "2026-06-01", devices: 100, compliance: 80,
                              sip: 100, firewall: 90, gatekeeper: 95)],
            previous: []
        )
        let keys = Set(rollup.metrics.map(\.key))
        XCTAssertFalse(keys.contains("compliance"))
        XCTAssertTrue(keys.isSuperset(of: ["sip", "firewall", "gatekeeper"]))
    }

    func testDeviceWeightedSharedHelperIsReusable() {
        // FleetWorkbookModel reuses this helper for trend / baseline weighting.
        let summaries = [
            summary(date: "2026-06-01", devices: 100, fileVault: 90),
            summary(date: "2026-06-01", devices: 100, fileVault: 70),
        ]
        let weighted = FleetRollup.deviceWeighted(summaries, \.fileVaultPct, reach: .macs) ?? 0
        XCTAssertEqual(weighted, 80, accuracy: 0.001)
    }

    // MARK: - Deltas

    func testDeltaIsCurrentMinusPrevious() {
        let rollup = FleetRollup.compute(
            groupName: "Fleet",
            current: [summary(date: "2026-06-06", devices: 100, stale: 8, fileVault: 92)],
            previous: [summary(date: "2026-05-30", devices: 100, stale: 12, fileVault: 88)]
        )
        let fileVaultDelta: Double = metric(rollup, "fileVault")?.delta ?? 0
        XCTAssertEqual(fileVaultDelta, 4.0, accuracy: 0.01)
        XCTAssertEqual(metric(rollup, "stale")?.delta, -4)
    }

    func testSecurityScoreHasNoPriorAcrossAFactorChange() {
        let changed = FleetRollup.compute(
            groupName: "Fleet",
            current: [summary(date: "2026-06-06", devices: 100, security: 80, scoreBasis: "a=10,b=5")],
            previous: [summary(date: "2026-05-30", devices: 100, security: 70, scoreBasis: "a=10")]
        )
        XCTAssertEqual(metric(changed, "securityScore")?.value, 80)
        XCTAssertNil(metric(changed, "securityScore")?.previous)
        let same = FleetRollup.compute(
            groupName: "Fleet",
            current: [summary(date: "2026-06-06", devices: 100, security: 80, scoreBasis: "a=10")],
            previous: [summary(date: "2026-05-30", devices: 100, security: 70, scoreBasis: "a=10")]
        )
        XCTAssertEqual(metric(same, "securityScore")?.previous, 70)
    }

    func testDeltaNilWhenNoPrevious() {
        let rollup = FleetRollup.compute(
            groupName: "Fleet",
            current: [summary(date: "2026-06-06", devices: 100, fileVault: 92)],
            previous: []
        )
        XCTAssertNil(metric(rollup, "fileVault")?.delta)
    }

    // MARK: - Emitter: prior-period selection

    func testPriorSummaryPicksNewestBeyondLookback() {
        let summaries = [
            summary(date: "2026-05-20", devices: 100, compliance: 80),  // > 7d back
            summary(date: "2026-05-30", devices: 100, compliance: 85),  // ~7d back
            summary(date: "2026-06-06", devices: 100, compliance: 90),  // current
        ]
        let prior = FleetReportEmitter.priorSummary(summaries, lookbackDays: 7)
        XCTAssertEqual(prior?.date, "2026-05-30")
    }

    func testPriorSummaryFallsBackToImmediatelyPrior() {
        // Only two summaries one day apart; 7-day lookback finds none older →
        // fall back to the immediately-prior summary.
        let summaries = [
            summary(date: "2026-06-05", devices: 100, compliance: 85),
            summary(date: "2026-06-06", devices: 100, compliance: 90),
        ]
        XCTAssertEqual(FleetReportEmitter.priorSummary(summaries, lookbackDays: 7)?.date, "2026-06-05")
    }

    func testPriorSummaryNilForSingleSummary() {
        XCTAssertNil(
            FleetReportEmitter.priorSummary(
                [summary(date: "2026-06-06", devices: 100, compliance: 90)], lookbackDays: 7
            )
        )
    }

    // MARK: - Emitter: CSV + emit

    func testCSVHasHeaderAndFormattedDeltaColumns() {
        let rollup = FleetRollup.compute(
            groupName: "Fleet",
            current: [summary(date: "2026-06-06", devices: 100, stale: 8, fileVault: 92)],
            previous: [summary(date: "2026-05-30", devices: 100, stale: 12, fileVault: 88)]
        )
        let csv = FleetReportEmitter.csv(for: rollup)
        let lines = csv.split(separator: "\n")
        XCTAssertEqual(lines.first, "Metric,Current,Previous,Delta")
        let fileVault = try? XCTUnwrap(lines.first { $0.hasPrefix("FileVault %,") })
        XCTAssertEqual(fileVault, "FileVault %,92.0%,88.0%,+4.0pp")
        let stale = try? XCTUnwrap(lines.first { $0.hasPrefix("Stale Macs,") })
        XCTAssertEqual(stale, "Stale Macs,8,12,-4")
    }

    /// A metric label is text, so the CSV guards it like every other CSV writer does.
    func testCSVGuardsAndQuotesAMetricLabel() {
        for hostile in ["=cmd", "+1", "-1+1", "@SUM(A1)"] {
            let rollup = FleetRollup(
                groupName: "Fleet", profileCount: 1, totalDevices: 1,
                metrics: [.init(key: "k", label: hostile, unit: .count, value: 3, previous: 2)])
            XCTAssertEqual(FleetReportEmitter.csv(for: rollup).split(separator: "\n").last,
                           "\t\(hostile),3,2,+1", hostile)
        }
        let comma = FleetRollup(
            groupName: "Fleet", profileCount: 1, totalDevices: 1,
            metrics: [.init(key: "k", label: "a,b", unit: .count, value: 3, previous: 2)])
        XCTAssertTrue(FleetReportEmitter.csv(for: comma).contains("\"a,b\",3,2,+1"))
    }

    func testRollupNilWhenNoProfileHasSummaries() {
        let group = ReportGroup(name: "Empty", workspaces: ["a", "b"])
        XCTAssertNil(
            FleetReportEmitter.rollup(for: group, summariesByProfile: [[], []], lookbackDays: 7)
        )
    }

    func testEmitWritesConsolidatedCSVToDir() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }

        let group = ReportGroup(name: "Production Fleet", workspaces: ["prod", "dev"])
        let byProfile: [String: [DailySummary]] = [
            "prod": [
                summary(date: "2026-05-30", devices: 100, compliance: 88),
                summary(date: "2026-06-06", devices: 100, compliance: 92),
            ],
            "dev": [summary(date: "2026-06-06", devices: 20, compliance: 70)],
        ]
        let url = try FleetReportEmitter.emit(
            group: group, lookbackDays: 7, timestamp: "2026-06-06_120000",
            outputDir: dir, summariesFor: { byProfile[$0] ?? [] }
        )
        let written = try XCTUnwrap(url)
        XCTAssertEqual(written.lastPathComponent, "fleet-Production-Fleet-2026-06-06_120000.csv")
        let text = try String(contentsOf: written, encoding: .utf8)
        XCTAssertTrue(text.contains("Metric,Current,Previous,Delta"))
        XCTAssertTrue(text.contains("Macs,120,"))
    }

    func testEmitReturnsNilWhenGroupHasNoData() throws {
        let group = ReportGroup(name: "Empty", workspaces: ["x"])
        let url = try FleetReportEmitter.emit(
            group: group, lookbackDays: 7, timestamp: "2026-06-06_120000",
            outputDir: FileManager.default.temporaryDirectory, summariesFor: { _ in [] }
        )
        XCTAssertNil(url)
    }

    /// A count that is not a whole number in range reads as a dash, never traps.
    func testCountFormattingNeverTrapsOnANonFiniteOrHugeValue() {
        for value in [Double.infinity, .nan, 1e30] {
            XCTAssertEqual(FleetReportEmitter.format(value, unit: .count), "—")
            XCTAssertEqual(FleetReportEmitter.formatDelta(value, unit: .count), "—")
        }
        XCTAssertEqual(FleetReportEmitter.format(12.4, unit: .count), "12")
        XCTAssertEqual(FleetReportEmitter.formatDelta(3.0, unit: .count), "+3")
    }
}
