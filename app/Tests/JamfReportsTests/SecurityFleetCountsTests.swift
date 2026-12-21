import XCTest
@testable import JamfReports

final class SecurityFleetCountsTests: XCTestCase {

    private typealias Control = SecurityFleetCounts.Control

    // MARK: - Characterization: the summary writer

    private var securityFixture: URL {
        TestFixtures.root.appendingPathComponent("jamf-cli-data/security/security.json")
    }

    /// Runs the summary writer over one security snapshot and returns what it wrote.
    private func writtenSummary(
        config: ReportConfig = ReportConfig(), security: Data? = nil,
        computers: [[String: Any]]? = nil, inventorySummary: URL? = nil
    ) throws -> DailySummary {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-fleet-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let dataDir = root.appendingPathComponent("data", isDirectory: true)
        let stamp = DateFormatter()
        stamp.locale = Locale(identifier: "en_US_POSIX")
        stamp.dateFormat = "yyyyMMdd'T'HHmmss"
        let name = stamp.string(from: Date.testNoon.addingTimeInterval(-3600))
        let securityDir = dataDir.appendingPathComponent("security", isDirectory: true)
        try FileManager.default.createDirectory(at: securityDir, withIntermediateDirectories: true)
        try (security ?? Data(contentsOf: securityFixture))
            .write(to: securityDir.appendingPathComponent("security_\(name).json"))
        if let computers {
            let dir = dataDir.appendingPathComponent("computers", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try JSONSerialization.data(withJSONObject: computers)
                .write(to: dir.appendingPathComponent("computers_\(name).json"))
        }
        if let inventorySummary {
            let dir = dataDir.appendingPathComponent("inventory-summary", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try TestFixtures.copyFile(
                inventorySummary,
                to: dir.appendingPathComponent("inventory-summary_\(name).json"))
        }
        let summaries = root.appendingPathComponent("summaries", isDirectory: true)
        ReportEngine(config: config, dataDir: dataDir)
            .emitSummaryJSON(summariesDir: summaries, day: .testNoon)
        return try XCTUnwrap(SummaryJSONParser.parseDirectory(summaries).first)
    }

    /// The fixture is the dummy tenant: 101 Macs, FileVault 100, SIP 1, Firewall 0, Gatekeeper
    /// 100 in the summary; its rows say SIP is NOT_COLLECTED on 100 Macs (not reported, so not
    /// failing) and Gatekeeper is DISABLED on one. P0 = 1 + 0 + 101; P1 = 1. Shares: FileVault
    /// 99.0, SIP 100 (the one Mac that reported it), Firewall 0.0, Gatekeeper 99.0, at weights
    /// 15, 10, 10 and 5: (1485.1 + 1000 + 0 + 495.0) / 40 = 74.5. Before 2.9 counted only Macs
    /// measured off, P0 was 202 and the score 33.3.
    func testSecurityFixtureThroughTheSummaryWriterCountsOnlyMeasuredMacs() throws {
        let summary = try writtenSummary()
        XCTAssertEqual(summary.actionItemsP0, 102)
        XCTAssertEqual(summary.actionItemsP1, 1)
        XCTAssertEqual(try XCTUnwrap(summary.securityScore), 74.5, accuracy: 0.001)
    }

    /// A security summary with the counts only, in the `pro report security` shape.
    private func summaryOnly(_ counts: [String: Int]) throws -> Data {
        try JSONSerialization.data(withJSONObject: [["section": "summary", "data": counts]])
    }

    /// No `total_devices`: the writer takes the total from inventory-summary (the real
    /// fixture, 101 Macs) and counts the gaps against it, as before.
    /// P0 = 11 + 0 + 30; P1 = 1; shares 89.11, 100, 70.30 and 99.01 at 15, 10, 10 and 5:
    /// (1336.6 + 1000 + 703.0 + 495.0) / 40 = 88.4.
    func testSummaryWithoutATotalUsesTheInventoryTotal() throws {
        let summary = try writtenSummary(
            security: summaryOnly([
                "filevault_encrypted": 90, "sip_enabled": 101, "firewall_enabled": 71,
                "gatekeeper_enabled": 100,
            ]),
            inventorySummary: TestFixtures.root.appendingPathComponent(
                "jamf-cli-data/inventory-summary/inventory-summary.json"))
        XCTAssertEqual(summary.totalDevices, 101)
        XCTAssertEqual(summary.actionItemsP0, 41)
        XCTAssertEqual(summary.actionItemsP1, 1)
        XCTAssertEqual(try XCTUnwrap(summary.securityScore), 88.4, accuracy: 0.001)
    }

    /// No `firewall_enabled`: P0 counts FileVault and SIP only and the score leaves the
    /// firewall out, as before. P0 = 11 + 0; score = (89.11 x 15 + 100 x 10 + 99.01 x 5) / 30
    /// = (1336.6 + 1000 + 495.0) / 30 = 94.4.
    func testSummaryWithoutAFirewallCountLeavesItOut() throws {
        let summary = try writtenSummary(security: summaryOnly([
            "total_devices": 101, "filevault_encrypted": 90, "sip_enabled": 101,
            "gatekeeper_enabled": 100,
        ]))
        XCTAssertEqual(summary.actionItemsP0, 11)
        XCTAssertEqual(summary.actionItemsP1, 1)
        XCTAssertEqual(try XCTUnwrap(summary.securityScore), 94.4, accuracy: 0.001)
        XCTAssertNil(summary.firewallPct)
    }

    // MARK: - Fixtures

    private func fixtureItems() throws -> [SecurityReportItem] {
        try JSONDecoder().decode(
            [SecurityReportItem].self, from: Data(contentsOf: securityFixture))
    }

    private func fixtureCounts(_ policy: SecurityControlPolicy) throws -> SecurityFleetCounts {
        try XCTUnwrap(SecurityFleetCounts.build(
            items: fixtureItems(), hardware: [:], policy: policy))
    }

    private func score(_ fleet: SecurityFleetCounts, _ policy: SecurityControlPolicy)
        -> SecurityScore {
        SecurityScoreTestSupport.score(fleet, policy: policy)
    }

    private func measure(
        _ passing: Int, of evaluated: Int, notReported: Int = 0, macs: Int = 0
    ) -> SecurityScoreMeasure {
        SecurityScoreMeasure(
            passing: passing, evaluated: evaluated, notReported: notReported, macs: macs)
    }

    private func controls(_ yaml: String) throws -> SecurityControlPolicy {
        try ConfigLoader.loadFromString(yaml).resolvedSecurityPolicy
    }

    // MARK: - Default policy

    /// Without device rows the summary is the whole count: a Mac that is not on is off.
    func testDefaultPolicyIsTodaysArithmetic() throws {
        let summary = try XCTUnwrap(fixtureItems().lazy.compactMap { item -> SecuritySummaryData? in
            if case .summary(let section) = item { return section.data }
            return nil
        }.first)
        let fleet = SecurityFleetCounts.build(
            totalDevices: 101, onCounts: SecurityFleetCounts.onCounts(summary), devices: [],
            hardware: [:], policy: .default)
        XCTAssertEqual(fleet.totalDevices, 101)
        XCTAssertEqual(fleet.controls, [
            .fileVault: Control(level: .fail, on: 100, fail: 1, warning: 0),
            .sip: Control(level: .fail, on: 1, fail: 100, warning: 0),
            .firewall: Control(level: .fail, on: 0, fail: 101, warning: 0),
            .gatekeeper: Control(level: .fail, on: 100, fail: 1, warning: 0),
        ])
        XCTAssertEqual(fleet.p0, 202)
        XCTAssertEqual(fleet.p0NotReported, 0)
        XCTAssertEqual(fleet.p1, 1)
        XCTAssertEqual(fleet.fileVaultOffHardwareEncrypted, 0)
        XCTAssertEqual(fleet.scoreMeasure(for: .fileVault),
                       measure(100, of: 101, notReported: 0, macs: 101))
        XCTAssertEqual(fleet.scoreMeasure(for: .sip),
                       measure(1, of: 101, notReported: 0, macs: 101))
        XCTAssertEqual(fleet.scoreMeasure(for: .firewall),
                       measure(0, of: 101, notReported: 0, macs: 101))
        XCTAssertEqual(fleet.scoreMeasure(for: .gatekeeper),
                       measure(100, of: 101, notReported: 0, macs: 101))
        // (99.01 x 15 + 0.99 x 10 + 0 x 10 + 99.01 x 5) / 40 = 1990.1 / 40 = 49.75
        XCTAssertEqual(score(fleet, .default).value, 49.8, accuracy: 0.001)

        // GoldenFleet case A's counts: P0 = 10 + 0 + 5, P1 = 2, score
        // (96 x 15 + 100 x 10 + 98 x 10 + 99.2 x 5) / 40 = 3916 / 40.
        let golden = SecurityFleetCounts.build(
            totalDevices: 250,
            onCounts: [.fileVault: 240, .sip: 250, .firewall: 245, .gatekeeper: 248],
            devices: [], hardware: [:], policy: .default)
        XCTAssertEqual(golden.p0, 15)
        XCTAssertEqual(golden.p1, 2)
        XCTAssertEqual(score(golden, .default).value, 97.9, accuracy: 0.001)
    }

    func testOnCountsReadTheSummaryKeys() throws {
        let summary = try XCTUnwrap(fixtureItems().lazy.compactMap { item -> SecuritySummaryData? in
            if case .summary(let section) = item { return section.data }
            return nil
        }.first)
        XCTAssertEqual(SecurityFleetCounts.onCounts(summary),
                       [.fileVault: 100, .sip: 1, .firewall: 0, .gatekeeper: 100])
    }

    /// A control the summary carries no count for is left out: no P0 without FileVault (as
    /// before), no P1 without Gatekeeper, and the score lists the control as missing.
    func testAControlWithoutASummaryCountIsAbsent() {
        let fleet = SecurityFleetCounts.build(
            totalDevices: 10, onCounts: [.sip: 9], devices: [], hardware: [:], policy: .default)
        XCTAssertEqual(Set(fleet.controls.keys), [.sip])
        XCTAssertNil(fleet.p0)
        XCTAssertNil(fleet.p1)
        let withFileVault = SecurityFleetCounts.build(
            totalDevices: 10, onCounts: [.fileVault: 7, .sip: 9], devices: [], hardware: [:],
            policy: .default)
        XCTAssertEqual(withFileVault.p0, 4)
        XCTAssertTrue(score(withFileVault, .default).missing.contains { $0.kind == .firewall })
        XCTAssertNil(withFileVault.scoreMeasure(for: .firewall), "no count: no measure")
    }

    func testBuildFromItemsIsNilWithoutASummarySection() throws {
        let devicesOnly = try fixtureItems().filter {
            if case .summary = $0 { return false }
            return true
        }
        XCTAssertNil(SecurityFleetCounts.build(items: devicesOnly, hardware: [:], policy: .default))
        XCTAssertNil(SecurityFleetCounts.build(items: [], hardware: [:], policy: .default))
    }

    /// Intended change: a summary count above the total gives no off Macs. Before, the
    /// difference went negative and lowered P0.
    func testACountAboveTheTotalIsNotANegativeGap() {
        let fleet = SecurityFleetCounts.build(
            totalDevices: 10, onCounts: [.fileVault: 12, .sip: 8], devices: [], hardware: [:],
            policy: .default)
        XCTAssertEqual(fleet.controls[.fileVault]?.fail, 0)
        XCTAssertEqual(fleet.p0, 2)
    }

    // MARK: - Levels

    func testSIPAtWarningLeavesP0AndScoresAsCompliant() throws {
        let policy = try controls("security_policy:\n  controls:\n    sip: warning\n")
        let fleet = try fixtureCounts(policy)
        XCTAssertEqual(
            fleet.controls[.sip],
            Control(level: .warning, on: 1, fail: 0, warning: 0, notReported: 100),
            "the 100 Macs that did not report SIP are not warnings either")
        XCTAssertEqual(fleet.p0, 1 + 101, "FileVault and Firewall only")
        XCTAssertEqual(fleet.scoreMeasure(for: .sip),
                       measure(1, of: 1, notReported: 100, macs: 101),
                       "the one Mac that reported")
        // (99.01 x 15 + 100 x 10 + 0 x 10 + 99.01 x 5) / 40 = 2980.2 / 40 = 74.5
        XCTAssertEqual(score(fleet, policy).value, 74.5, accuracy: 0.001)
    }

    func testFirewallAtIgnoreHasNoWeightAndIsNotMissing() throws {
        let policy = try controls("security_policy:\n  controls:\n    firewall: ignore\n")
        let fleet = try fixtureCounts(policy)
        XCTAssertEqual(fleet.controls[.firewall],
                       Control(level: .ignore, on: 0, fail: 0, warning: 0))
        XCTAssertEqual(fleet.p0, 1, "FileVault only: SIP's 100 Macs did not report")
        XCTAssertEqual(
            policy.resolvedScoreFactors(agents: [], baselines: []).map(\.id),
            SecurityScoreFactor.nativeDefaults.map(\.id).filter { $0 != "firewall" },
            "only the ignored control's factor goes")
        let result = score(fleet, policy)
        XCTAssertFalse(result.missing.contains { $0.kind == .firewall })
        XCTAssertEqual(result.available.map(\.id), ["filevault", "sip", "gatekeeper"])
        // (99.01 x 15 + 100 x 10 + 99.01 x 5) / 30 = 2980.2 / 30
        XCTAssertEqual(result.value, 99.3, accuracy: 0.001)
    }

    func testEachIgnoredControlLosesItsFactor() {
        let policy = SecurityControlPolicy(
            fileVault: .ignore, sip: .ignore, firewall: .warning, gatekeeper: .ignore)
        let ids = policy.resolvedScoreFactors(agents: [], baselines: []).map(\.id)
        XCTAssertEqual(ids, [
            "firewall", "secure_boot", "bootstrap_token", "os_current", "xprotect_current",
            "patch_compliance", "checked_in",
        ], "Gatekeeper's level counts for the score too")
        let firewall = policy.resolvedScoreFactors(agents: [], baselines: [])
            .first { $0.kind == .firewall }
        XCTAssertEqual(firewall, SecurityScoreFactor.nativeDefaults[2],
                       "a warning keeps its factor and weight")
    }

    func testGatekeeperLevelsMoveP1() {
        let onCounts: [SecurityControl: Int] = [.fileVault: 10, .gatekeeper: 7]
        let p1 = SecurityControlLevel.allCases.map { level in
            SecurityFleetCounts.build(
                totalDevices: 10, onCounts: onCounts, devices: [], hardware: [:],
                policy: SecurityControlPolicy(gatekeeper: level)).p1
        }
        XCTAssertEqual(p1, [3, 0, 0], "fail, warning, ignore")
    }

    // MARK: - Hardware rule

    /// Real `pro report security` device row: FileVault as given, every other control on.
    private func row(_ name: String, serial: String, fileVault: String) -> [String: Any] {
        ["section": "device", "name": name, "serial": serial, "os_version": "15.4.1",
         "filevault": fileVault, "sip": "ENABLED", "firewall": true,
         "gatekeeper": "APP_STORE_AND_IDENTIFIED_DEVELOPERS"]
    }

    /// Four Macs, FileVault on one: Apple silicon and a T2 Mac (hardware-encrypted), an
    /// Intel Mac without T2, and one with no serial matched by its unique name.
    private func hardwareFleetJSON(
        fileVaultOn: Int = 1, offValue: String = "UNENCRYPTED"
    ) throws -> Data {
        let summary: [String: Any] = ["section": "summary", "data": [
            "total_devices": 5, "filevault_encrypted": fileVaultOn, "sip_enabled": 5,
            "firewall_enabled": 5, "gatekeeper_enabled": 5,
        ]]
        return try JSONSerialization.data(withJSONObject: [summary,
            row("on-mac", serial: "ON1", fileVault: "ENCRYPTED"),
            row("as-mac", serial: "AS1", fileVault: offValue),
            row("t2-mac", serial: "T21", fileVault: offValue),
            row("intel-mac", serial: "IN1", fileVault: offValue),
            row("lab-mac", serial: "", fileVault: offValue),
        ])
    }

    private let computers: [[String: Any]] = [
        ["general": ["name": "as-mac"], "hardware": ["serialNumber": "AS1", "appleSilicon": true]],
        ["general": ["name": "t2-mac"],
         "hardware": ["serialNumber": "T21", "modelIdentifier": "MacBookPro16,2"]],
        ["general": ["name": "intel-mac"],
         "hardware": ["serialNumber": "IN1", "appleSilicon": false,
                      "modelIdentifier": "MacBookPro14,1"]],
        ["general": ["name": "lab-mac"], "hardware": ["appleSilicon": true]],
    ]

    private func hardwareCounts(
        _ policy: SecurityControlPolicy, fileVaultOn: Int = 1, offValue: String = "UNENCRYPTED"
    ) throws -> SecurityFleetCounts {
        let items = try JSONDecoder().decode(
            [SecurityReportItem].self,
            from: hardwareFleetJSON(fileVaultOn: fileVaultOn, offValue: offValue))
        return try XCTUnwrap(SecurityFleetCounts.build(
            items: items, hardware: HardwareEncryption.index(computers: computers),
            policy: policy))
    }

    /// Apple silicon, T2 and the no-serial Mac matched by name move to warning; Intel stays.
    func testHardwareRuleAtWarningMovesHardwareEncryptedMacsToWarning() throws {
        let policy = SecurityControlPolicy(fileVaultOffHardwareEncrypted: .warning)
        let fleet = try hardwareCounts(policy)
        XCTAssertEqual(fleet.controls[.fileVault],
                       Control(level: .fail, on: 1, fail: 1, warning: 3))
        XCTAssertEqual(fleet.fileVaultOffHardwareEncrypted, 3)
        XCTAssertEqual(fleet.p0, 1)
        XCTAssertEqual(fleet.scoreMeasure(for: .fileVault),
                       measure(4, of: 5, notReported: 0, macs: 5),
                       "a share of the whole fleet")
    }

    /// The rule finds the Macs whose FileVault is off by the workspace's own off values; the
    /// summary's on count still comes from jamf-cli.
    func testHardwareRuleFollowsTheWorkspaceFileVaultVocabulary() throws {
        let withWords = SecurityControlPolicy(
            fileVaultOffHardwareEncrypted: .warning, offValues: [.fileVault: ["Bare"]])
        let fleet = try hardwareCounts(withWords, offValue: "Bare")
        XCTAssertEqual(fleet.controls[.fileVault],
                       Control(level: .fail, on: 1, fail: 1, warning: 3))
        XCTAssertEqual(fleet.fileVaultOffHardwareEncrypted, 3)

        let without = SecurityControlPolicy(fileVaultOffHardwareEncrypted: .warning)
        let unread = try hardwareCounts(without, offValue: "Bare")
        XCTAssertEqual(unread.controls[.fileVault],
                       Control(level: .fail, on: 1, fail: 0, warning: 0, notReported: 4),
                       "words the policy cannot read are not reported, not failures")
        XCTAssertEqual(unread.fileVaultOffHardwareEncrypted, 0)
    }

    func testHardwareRuleAtIgnoreDropsHardwareEncryptedMacs() throws {
        let policy = SecurityControlPolicy(fileVaultOffHardwareEncrypted: .ignore)
        let fleet = try hardwareCounts(policy)
        XCTAssertEqual(fleet.controls[.fileVault],
                       Control(level: .fail, on: 1, fail: 1, warning: 0))
        XCTAssertEqual(fleet.fileVaultOffHardwareEncrypted, 3)
        XCTAssertEqual(fleet.p0, 1)
        XCTAssertEqual(fleet.scoreMeasure(for: .fileVault),
                       measure(1, of: 2, notReported: 0, macs: 5))
    }

    /// Not counted means not counted in the score either: FileVault's share is the same as
    /// for a fleet without the three Macs the rule dropped (1 of the 2 left).
    func testHardwareRuleAtIgnoreLeavesThoseMacsOutOfTheFileVaultShare() throws {
        let policy = SecurityControlPolicy(fileVaultOffHardwareEncrypted: .ignore)
        let withDropped = score(try hardwareCounts(policy), policy)
        let without = score(SecurityFleetCounts.build(
            totalDevices: 2,
            onCounts: [.fileVault: 1, .sip: 2, .firewall: 2, .gatekeeper: 2],
            devices: [], hardware: [:], policy: policy), policy)
        XCTAssertEqual(withDropped.value, without.value, accuracy: 0.0001)
        XCTAssertEqual(withDropped.parts.map(\.share), without.parts.map(\.share))
        // (50 x 15 + 100 x 10 + 100 x 10 + 100 x 5) / 40 = 81.25, rounded to a tenth
        XCTAssertEqual(withDropped.value, 81.3, accuracy: 0.001)
    }

    /// Every Mac hardware-encrypted with FileVault off and dropped: FileVault has no share
    /// this run, neither 0% nor 100%, so the score leaves it out.
    /// No `total_devices` is no fleet size: P0 and P1 are absent, not 0.
    func testBuildFromItemsIsNilWhenTheSummaryHasNoTotal() throws {
        let json = try JSONSerialization.data(withJSONObject: [
            ["section": "summary", "data": ["filevault_encrypted": 3, "gatekeeper_enabled": 3]],
        ])
        let items = try JSONDecoder().decode([SecurityReportItem].self, from: json)
        XCTAssertNil(SecurityFleetCounts.build(items: items, hardware: [:], policy: .default))
    }

    func testHardwareRuleAtIgnoreOverTheWholeFleetDropsTheFileVaultMetric() throws {
        let summary: [String: Any] = ["section": "summary", "data": [
            "total_devices": 2, "filevault_encrypted": 0, "sip_enabled": 2,
            "firewall_enabled": 1, "gatekeeper_enabled": 2,
        ]]
        let json = try JSONSerialization.data(withJSONObject: [summary,
            row("as-mac", serial: "AS1", fileVault: "UNENCRYPTED"),
            row("t2-mac", serial: "T21", fileVault: "UNENCRYPTED"),
        ])
        let policy = SecurityControlPolicy(fileVaultOffHardwareEncrypted: .ignore)
        let fleet = try XCTUnwrap(SecurityFleetCounts.build(
            items: JSONDecoder().decode([SecurityReportItem].self, from: json),
            hardware: HardwareEncryption.index(computers: computers), policy: policy))
        XCTAssertEqual(fleet.fileVaultOffHardwareEncrypted, 2)
        XCTAssertNil(fleet.scoreMeasure(for: .fileVault)?.share, "no Mac is left to judge")
        let result = score(fleet, policy)
        XCTAssertEqual(result.available.map(\.id), ["sip", "firewall", "gatekeeper"])
        XCTAssertTrue(result.missing.contains { $0.kind == .fileVault })
        // (100 x 10 + 50 x 10 + 100 x 5) / 25
        XCTAssertEqual(result.value, 80.0, accuracy: 0.001)
    }

    /// A typed hardware level stricter than FileVault's moves those Macs to fail, and the
    /// "more hardware-encrypted" count does not name them, since they are plain failures.
    func testHardwareRuleAtFailWithFileVaultAtWarningMovesThemToFail() throws {
        let policy = SecurityControlPolicy(
            fileVault: .warning, fileVaultOffHardwareEncrypted: .fail)
        let fleet = try hardwareCounts(policy)
        XCTAssertEqual(fleet.controls[.fileVault],
                       Control(level: .warning, on: 1, fail: 3, warning: 1))
        XCTAssertEqual(fleet.fileVaultOffHardwareEncrypted, 0)
        XCTAssertEqual(fleet.p0, 3)
        XCTAssertEqual(fleet.scoreMeasure(for: .fileVault),
                       measure(2, of: 5, notReported: 0, macs: 5),
                       "a share of the whole fleet")
    }

    func testFileVaultAtIgnoreWithTheRuleMovesNothing() throws {
        let policy = SecurityControlPolicy(
            fileVault: .ignore, fileVaultOffHardwareEncrypted: .warning)
        let fleet = try hardwareCounts(policy)
        XCTAssertEqual(fleet.controls[.fileVault],
                       Control(level: .ignore, on: 1, fail: 0, warning: 0))
        XCTAssertEqual(fleet.fileVaultOffHardwareEncrypted, 0)
        XCTAssertEqual(fleet.p0, 0)
    }

    /// Without the rule, or with a hardware level equal to FileVault's, rows move nothing.
    func testWithoutTheRuleRowsMoveNothing() throws {
        for policy in [SecurityControlPolicy.default,
                       SecurityControlPolicy(fileVaultOffHardwareEncrypted: .fail)] {
            let fleet = try hardwareCounts(policy)
            XCTAssertEqual(fleet.controls[.fileVault],
                           Control(level: .fail, on: 1, fail: 4, warning: 0))
            XCTAssertEqual(fleet.fileVaultOffHardwareEncrypted, 0)
        }
    }

    /// The summary counts the fleet; rows only pick which of its off Macs move. Three rows
    /// qualify, but the summary says only two Macs have FileVault off.
    func testMovedMacsNeverExceedTheSummarysOffCount() throws {
        let policy = SecurityControlPolicy(fileVaultOffHardwareEncrypted: .warning)
        let fleet = try hardwareCounts(policy, fileVaultOn: 3)
        XCTAssertEqual(fleet.controls[.fileVault],
                       Control(level: .fail, on: 3, fail: 0, warning: 2))
        XCTAssertEqual(fleet.fileVaultOffHardwareEncrypted, 2)
    }

    // MARK: - The summary writer

    func testSummaryWriterFollowsTheWorkspacePolicy() throws {
        let config = try ConfigLoader.loadFromString("""
        security_policy:
          controls:
            sip: warning
            gatekeeper: ignore
        """)
        let summary = try writtenSummary(config: config)
        XCTAssertEqual(summary.actionItemsP0, 1 + 101, "FileVault and Firewall; SIP is a warning")
        XCTAssertEqual(summary.actionItemsP1, 0)
        // Gatekeeper is not scored: (99.01 x 15 + 100 x 10 + 0 x 10) / 35 = 71.0
        XCTAssertEqual(try XCTUnwrap(summary.securityScore), 71.0, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(summary.sipPct), 1.0, accuracy: 0.05, "facts stay facts")

        let ignored = try writtenSummary(config: ConfigLoader.loadFromString(
            "security_policy:\n  controls:\n    firewall: ignore\n"))
        XCTAssertEqual(ignored.actionItemsP0, 1, "SIP's 100 Macs did not report")
        // Firewall is not scored: (99.01 x 15 + 100 x 10 + 99.01 x 5) / 30.
        XCTAssertEqual(try XCTUnwrap(ignored.securityScore), 99.3, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(ignored.firewallPct), 0, accuracy: 0.001)
    }

    /// The writer reads the computers snapshot once, for the proxy and the counts alike.
    func testSummaryWriterMovesHardwareEncryptedMacs() throws {
        let config = try ConfigLoader.loadFromString(
            "security_policy:\n  filevault_off_hardware_encrypted: warning\n")
        let summary = try writtenSummary(
            config: config, security: hardwareFleetJSON(), computers: computers)
        XCTAssertEqual(summary.actionItemsP0, 1, "only the Intel Mac")
        // FileVault 4 of 5 compliant, SIP, Firewall and Gatekeeper 5 of 5:
        // (80 x 15 + 100 x 10 + 100 x 10 + 100 x 5) / 40 = 92.5.
        XCTAssertEqual(try XCTUnwrap(summary.securityScore), 92.5, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(summary.compliancePct), 80, accuracy: 0.01)
        XCTAssertEqual(try XCTUnwrap(summary.fileVaultPct), 20, accuracy: 0.01)

        let ignored = try writtenSummary(
            config: ConfigLoader.loadFromString(
                "security_policy:\n  filevault_off_hardware_encrypted: ignore\n"),
            security: hardwareFleetJSON(), computers: computers)
        XCTAssertEqual(ignored.actionItemsP0, 1)
        // FileVault 1 of the 2 Macs left counted: (50 x 15 + 100 x 10 + 100 x 10 + 100 x 5) / 40
        // = 81.25, to a tenth.
        XCTAssertEqual(try XCTUnwrap(ignored.securityScore), 81.3, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(ignored.fileVaultPct), 20, accuracy: 0.01, "the fact")
    }

    // MARK: - The Security Posture service

    func testPostureSnapshotCarriesThePolicyAndItsCounts() throws {
        let policy = SecurityControlPolicy(sip: .warning)
        let snapshot = try SecurityPostureService.load(
            from: securityFixture, policy: policy, hardware: [:])
        XCTAssertEqual(snapshot.policy, policy)
        XCTAssertEqual(snapshot.fleetCounts, try fixtureCounts(policy))
        XCTAssertEqual(snapshot.sipEnabled, 1, "the tile's value is the summary's count")
    }

    /// The screen's "Checked in" label names the dates the factor counted under: a basis that
    /// reads dates only `computers` has counts the check-in alone without that snapshot.
    func testTheCheckedInLabelNamesTheBasisTheFactorCountedUnder() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-fleet-basis-\(UUID().uuidString)", isDirectory: true)
        let saved = ProcessInfo.processInfo.environment["JRC_TEST_WORKSPACES_ROOT"]
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
        defer {
            if let saved { setenv("JRC_TEST_WORKSPACES_ROOT", saved, 1) }
            else { unsetenv("JRC_TEST_WORKSPACES_ROOT") }
            try? FileManager.default.removeItem(at: root)
        }
        let profile = "checked-in-basis"
        let workspace = try XCTUnwrap(ProfileService.workspaceURL(for: profile))
        let dataDir = workspace.appendingPathComponent("jamf-cli-data")
        try FileManager.default.createDirectory(
            at: dataDir.appendingPathComponent("security"), withIntermediateDirectories: true)
        try hardwareFleetJSON().write(
            to: dataDir.appendingPathComponent("security/security_20261001T090000.json"))
        try "thresholds:\n  stale_basis: [check_in, inventory]\n".write(
            to: workspace.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
        XCTAssertEqual(SecurityPostureService.load(profile: profile).staleBasis, [.checkIn],
                       "no computers snapshot: the check-in alone")
        try FileManager.default.createDirectory(
            at: dataDir.appendingPathComponent("computers"), withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: computers).write(
            to: dataDir.appendingPathComponent("computers/computers_20261001T090000.json"))
        XCTAssertEqual(SecurityPostureService.load(profile: profile).staleBasis,
                       [.checkIn, .inventory], "the snapshot is there: the configured basis")
    }

    func testPostureLoadForAProfileUsesItsPolicyAndComputers() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-fleet-profile-\(UUID().uuidString)", isDirectory: true)
        let saved = ProcessInfo.processInfo.environment["JRC_TEST_WORKSPACES_ROOT"]
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
        defer {
            if let saved { setenv("JRC_TEST_WORKSPACES_ROOT", saved, 1) }
            else { unsetenv("JRC_TEST_WORKSPACES_ROOT") }
            try? FileManager.default.removeItem(at: root)
        }
        let profile = "fleet-counts"
        let workspace = try XCTUnwrap(ProfileService.workspaceURL(for: profile))
        let dataDir = workspace.appendingPathComponent("jamf-cli-data")
        for kind in ["security", "computers"] {
            try FileManager.default.createDirectory(
                at: dataDir.appendingPathComponent(kind), withIntermediateDirectories: true)
        }
        try hardwareFleetJSON().write(
            to: dataDir.appendingPathComponent("security/security_20261001T090000.json"))
        try JSONSerialization.data(withJSONObject: computers).write(
            to: dataDir.appendingPathComponent("computers/computers_20261001T090000.json"))

        let without = SecurityPostureService.load(profile: profile)
        XCTAssertEqual(without.policy, .default)
        XCTAssertEqual(without.fleetCounts.p0, 4)

        try "security_policy:\n  filevault_off_hardware_encrypted: ignore\n".write(
            to: workspace.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
        let with = SecurityPostureService.load(profile: profile)
        XCTAssertEqual(with.policy, SecurityControlPolicy(fileVaultOffHardwareEncrypted: .ignore))
        XCTAssertEqual(with.fleetCounts.p0, 1)
        XCTAssertEqual(with.fleetCounts.fileVaultOffHardwareEncrypted, 3)
    }
}
