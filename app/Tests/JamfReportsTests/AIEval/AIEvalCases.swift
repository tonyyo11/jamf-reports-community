import Foundation
@testable import JamfReports

/// One frozen input for the AI eval. Built through the app's real builders, so a change to a
/// builder changes the case; the figures are synthetic.
struct AIEvalCase: Sendable {
    enum Kind: String, Sendable { case insight, narrative, failure }
    enum Input: Sendable {
        case insight(FleetInsightInput)
        case narrative(ReportNarrativeInput)
        case failure(RunFailureInput)
    }

    let id: String
    let input: Input

    var kind: Kind {
        switch input {
        case .insight: return .insight
        case .narrative: return .narrative
        case .failure: return .failure
        }
    }

    /// The prompt text the graders compare against: the same string the generator sends, at the
    /// default token budget.
    var context: String {
        switch input {
        case .insight(let value): return value.promptContext()
        case .narrative(let value): return value.promptContext()
        case .failure(let value): return value.promptContext()
        }
    }
}

@MainActor
enum AIEvalCases {
    struct CaseError: Error { let id: String }

    static func all() throws -> [AIEvalCase] {
        try fleetCases() + trendCases() + auditCases() + postureCases()
            + narrativeCases() + failureCases()
    }

    // MARK: Fleet (Overview)

    private static func day(
        _ date: String, devices: Int = 500, fileVault: Double? = 90, os: Double? = 70,
        patch: Double? = 85, stale: Int? = 20, sip: Double? = 99, firewall: Double? = 95,
        gatekeeper: Double? = 98, compliance: Double? = 80, score: Double? = 75,
        p0: Int? = 10, p1: Int? = 4, proxy: Bool? = nil, patchBasis: String? = nil
    ) -> DailySummary {
        DailySummary(
            date: date, totalDevices: devices, fileVaultPct: fileVault, compliancePct: compliance,
            staleCount: stale, osCurrentPct: os, crowdstrikePct: nil, patchPct: patch,
            sipPct: sip, firewallPct: firewall, gatekeeperPct: gatekeeper, securityScore: score,
            actionItemsP0: p0, actionItemsP1: p1, complianceIsProxy: proxy, patchPctBasis: patchBasis)
    }

    private static let before = "2026-09-08", now = "2026-09-15"

    private static func fleet(_ id: String, _ current: DailySummary, _ previous: DailySummary?)
        -> AIEvalCase {
        AIEvalCase(id: id, input: .insight(.fleet(current: current, previous: previous)))
    }

    private static func fleetCases() -> [AIEvalCase] {
        [
            fleet("fleet-improving",
                  day(now, fileVault: 94, os: 80, patch: 92, stale: 8, score: 82, p0: 4, p1: 1),
                  day(before, fileVault: 90, os: 70, patch: 85, stale: 20, score: 75, p0: 10, p1: 4)),
            fleet("fleet-worsening",
                  day(now, fileVault: 84, os: 60, patch: 70, stale: 45, score: 61, p0: 22, p1: 9),
                  day(before, fileVault: 90, os: 70, patch: 85, stale: 20, score: 75, p0: 10, p1: 4)),
            fleet("fleet-mixed",
                  day(now, fileVault: 95, os: 62, patch: 88, stale: 31, score: 76),
                  day(before, fileVault: 90, os: 70, patch: 85, stale: 20, score: 75)),
            fleet("fleet-unchanged", day(now), day(before)),
            fleet("fleet-no-prior", day(now), nil),
            fleet("fleet-sparse-figures",
                  day(now, fileVault: nil, os: nil, patch: nil, stale: nil, sip: nil, firewall: nil,
                      gatekeeper: nil, compliance: 64, score: nil, p0: nil, p1: nil), nil),
            fleet("fleet-security-failing",
                  day(now, fileVault: 41.5, sip: 88, firewall: 52, gatekeeper: 70, p0: 240, p1: 150),
                  day(before, fileVault: 45, sip: 90, firewall: 60, gatekeeper: 72, p0: 200, p1: 140)),
            fleet("fleet-stale-count-falling",
                  day(now, stale: 3), day(before, stale: 60)),
            fleet("fleet-proxy-compliance-basis-change",
                  day(now, compliance: 71, proxy: false), day(before, compliance: 92, proxy: true)),
            fleet("fleet-patch-basis-change",
                  day(now, patch: 61, patchBasis: DailySummary.deviceWeightedPatchBasis),
                  day(before, patch: 85)),
            fleet("fleet-small-fleet",
                  day(now, devices: 12, fileVault: 83.3, stale: 1, p0: 2, p1: 0),
                  day(before, devices: 12, fileVault: 75, stale: 2, p0: 3, p1: 0)),
            // Most Macs lack a control: the model paired the good side's number with the gap.
            fleet("fleet-low-controls",
                  day(now, devices: 8, fileVault: nil, os: 25, patch: 60, stale: 0, sip: 25,
                      firewall: 25, gatekeeper: 75, compliance: 0, score: 44, p0: nil, p1: nil),
                  day(before, devices: 8, fileVault: nil, os: 25, patch: 50, stale: 0, sip: 25,
                      firewall: 25, gatekeeper: 75, compliance: 0, score: 41, p0: nil, p1: nil)),
            fleet("fleet-score-up-compliance-down",
                  day(now, compliance: 70, score: 88), day(before, compliance: 84, score: 70)),
        ]
    }

    // MARK: Trends

    private static func series(_ values: [Double]) -> [TrendPoint] {
        values.enumerated().map {
            TrendPoint(date: Date(timeIntervalSince1970: 1_788_000_000 + Double($0.offset) * 604_800),
                       value: $0.element)
        }
    }

    private static func trends(_ id: String, _ data: [TrendSeries.Metric: [Double]])
        throws -> AIEvalCase {
        let metrics: [TrendSeries.Metric] = [.fileVault, .patch, .stale, .osCurrent]
        let input = FleetInsightInput.trends(
            metrics: metrics.filter { data[$0] != nil },
            points: { series(data[$0] ?? []) },
            label: { $0.displayLabel(benchmarkLabel: "Compliance Benchmark",
                                      edrAgentName: "EDR agent") })
        guard let input else { throw CaseError(id: id) }
        return AIEvalCase(id: id, input: .insight(input))
    }

    private static func trendCases() throws -> [AIEvalCase] {
        [
            try trends("trends-improving", [.fileVault: [88, 90, 93, 96], .patch: [80, 84, 90, 94],
                                            .stale: [40, 30, 22, 12], .osCurrent: [55, 62, 70, 78]]),
            try trends("trends-worsening", [.fileVault: [96, 94, 91, 87], .patch: [94, 90, 84, 79],
                                            .stale: [10, 18, 29, 41], .osCurrent: [78, 72, 66, 60]]),
            try trends("trends-mixed", [.fileVault: [90, 91, 93, 95], .patch: [90, 88, 85, 80],
                                        .stale: [20, 20, 20, 20]]),
        ]
    }

    // MARK: Audit

    private static func finding(
        _ name: String, _ category: String, _ severity: String, _ affected: Int
    ) -> AuditFinding {
        AuditFinding(name: name, affected: affected, category: category,
                     recommendation: "r", severity: severity)
    }

    private static func auditCases() throws -> [AIEvalCase] {
        let unencrypted = finding("Unencrypted devices", "security", "CRITICAL", 12)
        let gatekeeper = finding("Gatekeeper disabled", "security", "WARNING", 3)
        let stale = finding("Stale check-in (>14 days)", "compliance", "WARNING", 101)
        let unscoped = finding("Policies with no scope", "hygiene", "WARNING", 6)
        let passing = finding("Audit record generation", "logging", "OK", 0)
        let fixed = finding("Firewall disabled", "security", "WARNING", 5)
        let cases: [(String, FleetInsightInput?)] = [
            ("audit-with-drift", .audit(
                findings: [unencrypted, gatekeeper, stale, unscoped, passing],
                drift: (newKeys: [unscoped.driftKey], resolved: [fixed]), mobile: [])),
            ("audit-no-prior-audit", .audit(
                findings: [unencrypted, stale, passing], drift: nil, mobile: [])),
            ("audit-mobile-findings", .audit(
                findings: [stale, passing], drift: nil,
                mobile: [(name: "Passcode not compliant", devices: 14),
                         (name: "Jailbreak detected", devices: 1)])),
        ]
        return try cases.map { id, input in
            guard let input else { throw CaseError(id: id) }
            return AIEvalCase(id: id, input: .insight(input))
        }
    }

    // MARK: Posture

    private static func postureCases() throws -> [AIEvalCase] {
        func device(_ name: String, _ serial: String, fileVault: String = "ENCRYPTED",
                    sip: String = "ENABLED", firewall: Bool = true) -> [String: Any] {
            ["section": "device", "name": name, "serial": serial, "os_version": "15.4.1",
             "filevault": fileVault, "sip": sip, "firewall": firewall, "gatekeeper": "ENABLED"]
        }
        let rows: [[String: Any]] = [
            ["section": "summary",
             "data": ["total_devices": 4, "filevault_encrypted": 2, "sip_enabled": 3,
                      "firewall_enabled": 3, "gatekeeper_enabled": 4]],
            device("mac-a", "AAA1", fileVault: "NOT_ENCRYPTED"),
            device("mac-b", "BBB2"), device("mac-c", "CCC3", fileVault: "NOT_ENCRYPTED"),
            device("mac-d", "DDD4", sip: "DISABLED", firewall: false),
        ]
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-ai-eval-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        try JSONSerialization.data(withJSONObject: rows).write(to: url)
        let security = try SecurityPostureService.load(from: url, policy: .default, hardware: [:])
        let compliance = try unwrap(
            CompliancePostureService.load(from: url, policy: .default, hardware: [:]),
            id: "posture-compliance")
        return [
            AIEvalCase(id: "posture-security", input: .insight(
                try unwrap(FleetInsightInput.posture(.security(security)), id: "posture-security"))),
            AIEvalCase(id: "posture-compliance", input: .insight(
                try unwrap(FleetInsightInput.posture(.compliance(compliance, showsBands: true)),
                                     id: "posture-compliance"))),
        ]
    }

    private static func unwrap<T>(_ value: T?, id: String) throws -> T {
        guard let value else { throw CaseError(id: id) }
        return value
    }

    // MARK: Narrative

    private static func narrative(_ id: String, _ fill: (inout CoreDashboard.ExecutiveSummaryMetrics) -> Void)
        -> AIEvalCase {
        var metrics = CoreDashboard.ExecutiveSummaryMetrics()
        fill(&metrics)
        return AIEvalCase(id: id, input: .narrative(ReportNarrativeInput(metrics: metrics)))
    }

    private static func narrativeCases() -> [AIEvalCase] {
        [
            narrative("narrative-healthy") {
                $0.totalDevices = 640; $0.managedCount = 640; $0.securityScore = 91
                $0.securityGrade = .a; $0.patchFleetCompliancePct = 96; $0.fileVaultPct = 99.2
                $0.sipPct = 100; $0.firewallPct = 98; $0.recentCount = 628; $0.offlineCount = 9
                $0.inactiveCount = 3; $0.dormantCount = 0; $0.actionItemsP0 = 2; $0.actionItemsP1 = 1
            },
            narrative("narrative-gaps") {
                $0.totalDevices = 1_200; $0.managedCount = 1_150; $0.securityScore = 58
                $0.securityGrade = .d; $0.patchFleetCompliancePct = 61; $0.fileVaultPct = 72.5
                $0.sipPct = 93; $0.firewallPct = 64; $0.recentCount = 900; $0.offlineCount = 150
                $0.inactiveCount = 110; $0.dormantCount = 40; $0.actionItemsP0 = 410
                $0.actionItemsP1 = 220
            },
            narrative("narrative-sparse") {
                $0.totalDevices = 85; $0.patchFleetCompliancePct = 77; $0.recentCount = 80
            },
        ]
    }

    // MARK: Run failure

    private static let runDate = Date(timeIntervalSince1970: 1_789_000_000)

    private static func failure(_ id: String, exit: Int32, log: [String]) -> AIEvalCase {
        AIEvalCase(id: id, input: .failure(RunFailureInput.build(
            label: "managed.refresh", exitCode: exit, runDate: runDate,
            rawLog: log.joined(separator: "\n"), profile: nil)))
    }

    private static func failureCases() -> [AIEvalCase] {
        [
            failure("failure-auth-expired", exit: 3, log: [
                "[info] profile example: collecting overview",
                "[error] pro report overview: exit 3: HTTP 401 unauthorized",
                "[error] credentials were rejected by the server; re-authenticate",
                "[partial] overview did not land",
            ]),
            failure("failure-timeout", exit: 1, log: [
                "[info] collecting patch-status for example",
                "[error] patch-status: timed out after 3600 s",
                "[info] patch-status took 3600s",
                "[partial] 1 source did not land: patch-status",
            ]),
            failure("failure-permission", exit: 5, log: [
                "[info] collecting computers for example",
                "[error] computers: exit 5: permission denied (HTTP 403)",
                "[error] hint: the API client needs the Read Computers privilege",
                "[partial] computers did not land",
            ]),
        ]
    }
}
