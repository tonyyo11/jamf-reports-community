import Foundation
import XCTest
@testable import JamfReports

final class RiskScoringServiceTests: XCTestCase {

    private static let rule = StaleRule(days: 30)

    func testSafeInputScoresClean() {
        let risk = RiskScoringService.score(input: .safe)
        XCTAssertEqual(risk.score, 0)
        XCTAssertEqual(risk.level, .clean)
        XCTAssertTrue(risk.triggered.isEmpty)
    }

    func testNoFileVaultIsHighRiskAlone() {
        // FileVault alone is 15 pts in v3.5 defaults — exactly the High band.
        var input = RiskScoringService.Input.safe
        input.fileVaultEncrypted = false
        let risk = RiskScoringService.score(input: input)

        XCTAssertEqual(risk.score, 15)
        XCTAssertEqual(risk.level, .high)
        XCTAssertEqual(risk.triggered.first?.factor, .noFileVault)
    }

    func testCriticalDeviceStacksMultipleFactors() {
        // FV off (15) + SIP off (8) + Firewall off (6) = 29 → Critical
        var input = RiskScoringService.Input.safe
        input.fileVaultEncrypted = false
        input.sipEnabled = false
        input.firewallEnabled = false
        let risk = RiskScoringService.score(input: input)

        XCTAssertEqual(risk.score, 29)
        XCTAssertEqual(risk.level, .critical)
        XCTAssertEqual(risk.triggered.map(\.factor),
                       [.noFileVault, .sipDisabled, .firewallDisabled])
    }

    func testMscpHighFailuresAreCapped() {
        // Default cap is 21 points = 3 High failures × 7. A device with 10
        // Highs should still only be charged 21 points, not 70.
        var input = RiskScoringService.Input.safe
        input.mscpHighFailures = 10
        let risk = RiskScoringService.score(input: input)

        XCTAssertEqual(risk.score, 21)
        XCTAssertEqual(risk.level, .critical)
        XCTAssertEqual(risk.triggered.first?.detail, "10 High failures")
    }

    func testNoBaselineOnlyPenalizesActiveDevices() {
        var inactive = RiskScoringService.Input.safe
        inactive.hasBaseline = false
        inactive.isStale = true

        let inactiveRisk = RiskScoringService.score(input: inactive)
        XCTAssertFalse(inactiveRisk.triggered.contains { $0.factor == .noBaseline },
                       "Stale device should not be penalized for missing baseline")

        var active = RiskScoringService.Input.safe
        active.hasBaseline = false
        let activeRisk = RiskScoringService.score(input: active)
        XCTAssertTrue(activeRisk.triggered.contains { $0.factor == .noBaseline })
    }

    func testSecurityAgentConnectivityIsOnlyScoredWhenAgentDeployed() {
        // nil = no agent configured / no EA data → do not penalize
        var noAgent = RiskScoringService.Input.safe
        noAgent.securityAgentConnected = nil
        XCTAssertEqual(RiskScoringService.score(input: noAgent).score, 0)

        // false = agent configured but disconnected → penalize
        var disconnected = RiskScoringService.Input.safe
        disconnected.securityAgentConnected = false
        XCTAssertEqual(RiskScoringService.score(input: disconnected).score, 5)
        XCTAssertTrue(
            RiskScoringService.score(input: disconnected).triggered
                .contains { $0.factor == .securityAgentDisconnected }
        )

        // true = agent connected → no penalty
        var connected = RiskScoringService.Input.safe
        connected.securityAgentConnected = true
        XCTAssertEqual(RiskScoringService.score(input: connected).score, 0)
    }

    // MARK: - Security-agent check (config-driven, replaces hardcoded Nessus)

    func testSecurityAgentCheckMatchesConnectedValueCaseInsensitively() {
        // connected_value is a case-insensitive substring match (config contract).
        let connected = RiskScoringService.SecurityAgentCheck(
            value: "Agent CONNECTED to cloud.tenable.com", connectedValue: "connected"
        )
        XCTAssertEqual(connected.isConnected, true)

        let disconnected = RiskScoringService.SecurityAgentCheck(
            value: "Unlinked", connectedValue: "connected"
        )
        XCTAssertEqual(disconnected.isConnected, false)
    }

    func testSecurityAgentCheckHasNoSignalForAnEmptyValue() {
        XCTAssertNil(RiskScoringService.SecurityAgentCheck(
            value: "", connectedValue: "connected"
        ).isConnected, "empty EA value = no data, not a finding")
        XCTAssertNil(RiskScoringService.SecurityAgentCheck(
            value: " ", connectedValue: ""
        ).isConnected)
    }

    /// Config's Add agent leaves connected_value blank, and Overview coverage then counts
    /// any value as connected. The Devices risk check read the same agent as unknown.
    func testSecurityAgentCheckCountsAnyValueWhenConnectedValueIsBlank() {
        XCTAssertEqual(RiskScoringService.SecurityAgentCheck(
            value: "Stopped", connectedValue: "  "
        ).isConnected, true)
    }

    /// 2.9 visual pass: a real fleet's Nessus column holds "Not Installed" for four Macs, and a
    /// substring match on "Installed" counted them connected (665 of 665).
    func testSecurityAgentCheckRefusesAValueThatSaysTheAgentIsAbsentOrOff() {
        func connected(_ value: String, _ expected: String) -> Bool? {
            RiskScoringService.SecurityAgentCheck(
                value: value, connectedValue: expected).isConnected
        }
        XCTAssertEqual(connected("Not Installed", "Installed"), false)
        XCTAssertEqual(connected("not installed", "installed"), false)
        XCTAssertEqual(connected("NotInstalled", "Installed"), false)
        XCTAssertEqual(connected("Uninstalled", "Installed"), false)
        XCTAssertEqual(connected("not running", "running"), false)
        XCTAssertEqual(connected("Disconnected", "connected"), false)
        XCTAssertEqual(connected("Inactive", "active"), false)
        XCTAssertEqual(connected("Installed, not running", "Installed"), false)
    }

    func testSecurityAgentCheckStillMatchesPositiveAndNeutralValues() {
        func connected(_ value: String, _ expected: String) -> Bool? {
            RiskScoringService.SecurityAgentCheck(
                value: value, connectedValue: expected).isConnected
        }
        XCTAssertEqual(connected("Installed", "Installed"), true)
        XCTAssertEqual(connected("Running (7.4.1)", "running"), true)
        XCTAssertEqual(connected("7.4.1", "7."), true)
        XCTAssertEqual(connected("Unknown", "Installed"), false, "no match, as before")
    }

    /// An operator who writes the negative as the connected value meant it.
    func testSecurityAgentCheckHonoursAConnectedValueThatIsItselfNegative() {
        XCTAssertEqual(RiskScoringService.SecurityAgentCheck(
            value: "Not Required", connectedValue: "Not Required").isConnected, true)
    }

    func testABlankConnectedValueStillCountsAnyValueEvenANegativeOne() {
        XCTAssertEqual(RiskScoringService.SecurityAgentCheck(
            value: "Not Installed", connectedValue: "").isConnected, true)
    }

    func testAdapterFeedsAgentCheckIntoScore() {
        let record = DeviceInventoryRecord(
            id: "JSS-200", jamfID: "200", name: "Mac-200", serial: "DEF456",
            osVersion: "15.4", model: "MacBookPro18,1", user: "bob",
            email: "bob@example.org", department: "Eng", building: "HQ",
            site: "main", ipAddress: "10.0.0.2", assetTag: "AT-002",
            managedState: "Managed", lastContact: "2026-05-10T12:00:00Z",
            lastInventory: "2026-05-10T12:00:00Z", daysSinceContact: 2,
            stale: false, fileVault: "Encrypted", sip: "Enabled",
            firewall: "Enabled", gatekeeper: "Enabled",
            bootstrapToken: "Escrowed",
            patchFailures: [], source: "jamf-cli"
        )
        let disconnectedInput = RiskScoringService.Input.from(
            record: record,
            agentCheck: .init(value: "Service not running", connectedValue: "Connected"),
            policy: .default,
            staleRule: Self.rule, now: Date()
        )
        XCTAssertEqual(disconnectedInput.securityAgentConnected, false)

        let noCheckInput = RiskScoringService.Input.from(
            record: record, policy: .default, staleRule: Self.rule, now: Date())
        XCTAssertNil(noCheckInput.securityAgentConnected)
    }

    func testAgentFactorLabelsAreConfigDrivenNotHardcoded() {
        let factor = DeviceRisk.Factor.securityAgentDisconnected
        XCTAssertEqual(factor.displayLabel, "Security Agent Disconnected")
        XCTAssertFalse(factor.displayLabel.localizedCaseInsensitiveContains("nessus"))
        XCTAssertFalse(factor.remediation.localizedCaseInsensitiveContains("nessus"))
        XCTAssertEqual(
            factor.displayLabel(agentName: "Nessus Agent", agentNames: []),
            "Nessus Agent Disconnected"
        )
        XCTAssertEqual(
            factor.remediation(agentName: "CrowdStrike Falcon", agentNames: []),
            "Re-link CrowdStrike Falcon via its deployment policy."
        )
        // Other factors ignore the agent name.
        XCTAssertEqual(
            DeviceRisk.Factor.noFileVault.displayLabel(agentName: "Anything", agentNames: []),
            "No FileVault Encryption"
        )
    }

    func testSecureBootMediumAndNoneScoreDifferently() {
        var medium = RiskScoringService.Input.safe
        medium.secureBootLevel = .medium
        var none = RiskScoringService.Input.safe
        none.secureBootLevel = .none

        XCTAssertEqual(RiskScoringService.score(input: medium).score, 5)
        XCTAssertEqual(RiskScoringService.score(input: none).score, 12)
    }

    func testInputFromInventoryRecordInterpretsStringStatuses() {
        let record = DeviceInventoryRecord(
            id: "JSS-100",
            jamfID: "100",
            name: "Mac-100",
            serial: "ABC123",
            osVersion: "15.4",
            model: "MacBookPro18,1",
            user: "alice",
            email: "alice@example.org",
            department: "Eng",
            building: "HQ",
            site: "main",
            ipAddress: "10.0.0.1",
            assetTag: "AT-001",
            managedState: "Managed",
            lastContact: "2026-05-10T12:00:00Z",
            lastInventory: "2026-05-10T12:00:00Z",
            daysSinceContact: 2,
            stale: false,
            fileVault: "Encrypted",
            sip: "Enabled",
            firewall: "Disabled",   // <- only failing one
            gatekeeper: "Enabled",
            bootstrapToken: "Escrowed",
            patchFailures: [],
            source: "jamf-cli"
        )

        let input = RiskScoringService.Input.from(
            record: record, policy: .default, staleRule: Self.rule, now: Date())

        XCTAssertTrue(input.fileVaultEncrypted)
        XCTAssertTrue(input.sipEnabled)
        XCTAssertFalse(input.firewallEnabled)
        XCTAssertTrue(input.gatekeeperEnabled)
        XCTAssertTrue(input.bootstrapEscrowed)
        XCTAssertEqual(RiskScoringService.score(input: input).score, 6)
    }

    func testBandThresholdsCoverAllLevels() {
        XCTAssertEqual(DeviceRisk.Level.from(score: 0), .clean)
        XCTAssertEqual(DeviceRisk.Level.from(score: 1), .low)
        XCTAssertEqual(DeviceRisk.Level.from(score: 9), .low)
        XCTAssertEqual(DeviceRisk.Level.from(score: 10), .medium)
        XCTAssertEqual(DeviceRisk.Level.from(score: 14), .medium)
        XCTAssertEqual(DeviceRisk.Level.from(score: 15), .high)
        XCTAssertEqual(DeviceRisk.Level.from(score: 19), .high)
        XCTAssertEqual(DeviceRisk.Level.from(score: 20), .critical)
        XCTAssertEqual(DeviceRisk.Level.from(score: 100), .critical)
    }

    /// The device list reads each Mac's controls once and hands them to the scorer; the score
    /// must equal the one the scorer reads for itself, under a workspace's own words too.
    func testPassedReadingsScoreLikeTheScorersOwn() {
        let policy = SecurityControlPolicy(
            onValues: [.firewall: ["Pass"]], offValues: [.firewall: ["Fail"], .sip: ["Enabled"]])
        let values = ["Encrypted", "Not encrypted", "Enabled", "Disabled", "Pass", "Fail", "", "1/2"]
        for (index, value) in values.enumerated() {
            // Each control gets a different value, so a reading handed to the wrong control shows.
            func at(_ offset: Int) -> String { values[(index + offset) % values.count] }
            let record = statusRecord(
                fileVault: value, sip: at(1), firewall: at(2), gatekeeper: at(3))
            let own = RiskScoringService.risk(
                for: record, policy: policy, staleRule: Self.rule, now: Date())
            let passed = RiskScoringService.risk(
                for: record, readings: policy.readings(of: record), policy: policy,
                staleRule: Self.rule, now: Date())
            XCTAssertEqual(passed.score, own.score, value)
            XCTAssertEqual(passed.triggered.map(\.factor), own.triggered.map(\.factor), value)
        }
    }

    // MARK: - Staleness follows the workspace's stale rule

    private func staleTriggered(
        _ record: DeviceInventoryRecord, _ rule: StaleRule
    ) -> DeviceRisk.TriggeredFactor? {
        RiskScoringService.risk(for: record, policy: .default, staleRule: rule, now: Date())
            .triggered.first { $0.factor == .staleOffline }
    }

    func testStaleFactorUsesTheConfiguredDayCount() {
        var record = statusRecord(fileVault: "Encrypted", sip: "Enabled",
                                  firewall: "Enabled", gatekeeper: "Enabled")
        record.daysSinceContact = 45
        XCTAssertEqual(staleTriggered(record, StaleRule(days: 30))?.detail,
                       "45 days since check-in")
        XCTAssertNil(staleTriggered(record, StaleRule(days: 60)),
                     "45 days is within a 60-day setting")
        XCTAssertNil(staleTriggered(record, StaleRule(days: 45)),
                     "exactly at the threshold is not stale")
    }

    func testStaleFactorUsesTheConfiguredBasis() {
        var record = statusRecord(fileVault: "Encrypted", sip: "Enabled",
                                  firewall: "Enabled", gatekeeper: "Enabled")
        record.daysSinceContact = 1
        record.checkInDate = Date().addingTimeInterval(-86_400)
        record.inventoryDate = Date().addingTimeInterval(-50 * 86_400)
        XCTAssertNil(staleTriggered(record, StaleRule(days: 30)))
        let both = StaleRule(days: 30, basis: [.checkIn, .inventory])
        XCTAssertEqual(staleTriggered(record, both)?.detail,
                       "50 days since check-in or inventory update")
    }

    func testFileVaultNotApplicableIsUnmeasuredNotOff() {
        let record = statusRecord(
            fileVault: "NOT_APPLICABLE", sip: "Enabled", firewall: "Enabled", gatekeeper: "Enabled")
        let input = RiskScoringService.Input.from(
            record: record, policy: .default, staleRule: Self.rule, now: Date())
        XCTAssertTrue(input.fileVaultEncrypted, "no FileVault risk factor for an unmeasured value")
        XCTAssertNil(SecurityControlPolicy.default.reading("NOT_APPLICABLE", for: .fileVault))
        XCTAssertEqual(SecurityControlPolicy.default.verdict(
            for: .fileVault, value: "NOT_APPLICABLE", hardwareEncrypted: nil), .unknown)
    }

    // MARK: - Status-string polarity

    private func statusRecord(
        fileVault: String, sip: String, firewall: String, gatekeeper: String
    ) -> DeviceInventoryRecord {
        DeviceInventoryRecord(
            id: "JSS-900", jamfID: "900", name: "Mac-900", serial: "POLARITY9",
            osVersion: "15.4", model: "MacBookPro18,1", user: "carol",
            email: "carol@example.org", department: "Eng", building: "HQ",
            site: "main", ipAddress: "10.0.0.9", assetTag: "AT-009",
            managedState: "Managed", lastContact: "2026-05-10T12:00:00Z",
            lastInventory: "2026-05-10T12:00:00Z", daysSinceContact: 1,
            stale: false, fileVault: fileVault, sip: sip,
            firewall: firewall, gatekeeper: gatekeeper,
            bootstrapToken: "Escrowed",
            patchFailures: [], source: "jamf-cli"
        )
    }

    /// "not enabled" contains "enabled" and "not encrypted" contains
    /// "encrypted", so testing positive substrings before negative ones scored
    /// every disabled control as passing — an unprotected Mac scored Clean and
    /// dropped out of the Priority filter. These are Jamf's own word-form
    /// export values.
    func testJamfWordFormNegativesScoreAsFailing() {
        let input = RiskScoringService.Input.from(record: statusRecord(
            fileVault: "Not Encrypted", sip: "Not Enabled",
            firewall: "Not Enabled", gatekeeper: "Off"
        ), policy: .default, staleRule: Self.rule, now: Date())
        XCTAssertFalse(input.fileVaultEncrypted, "\"Not Encrypted\" is not encrypted")
        XCTAssertFalse(input.sipEnabled, "\"Not Enabled\" is not enabled")
        XCTAssertFalse(input.firewallEnabled, "\"Not Enabled\" is not enabled")
        XCTAssertFalse(input.gatekeeperEnabled, "\"Off\" is not enabled")

        let risk = RiskScoringService.score(input: input)
        XCTAssertGreaterThan(risk.score, 0)
        XCTAssertNotEqual(risk.level, .clean, "an unprotected Mac must never score Clean")
    }

    /// Underscore forms reach us from the API path rather than the CSV export;
    /// normalization must fold them onto the same values.
    func testUnderscoreFormNegativesScoreAsFailing() {
        let input = RiskScoringService.Input.from(record: statusRecord(
            fileVault: "NOT_ENCRYPTED", sip: "NOT_ENABLED",
            firewall: "DISABLED", gatekeeper: "NOT_ENABLED"
        ), policy: .default, staleRule: Self.rule, now: Date())
        XCTAssertFalse(input.fileVaultEncrypted)
        XCTAssertFalse(input.sipEnabled)
        XCTAssertFalse(input.firewallEnabled)
        XCTAssertFalse(input.gatekeeperEnabled)
    }

    func testAffirmativeStatusesStillPass() {
        let input = RiskScoringService.Input.from(record: statusRecord(
            fileVault: "Encrypted", sip: "Enabled",
            firewall: "Enabled", gatekeeper: "Yes"
        ), policy: .default, staleRule: Self.rule, now: Date())
        XCTAssertTrue(input.fileVaultEncrypted)
        XCTAssertTrue(input.sipEnabled)
        XCTAssertTrue(input.firewallEnabled)
        XCTAssertTrue(input.gatekeeperEnabled)
    }

    /// An absent value is not a failing value — a control we never measured
    /// must not be scored as disabled.
    func testEmptyStatusIsNotScoredAsFailing() {
        let input = RiskScoringService.Input.from(record: statusRecord(
            fileVault: "", sip: "", firewall: "", gatekeeper: ""
        ), policy: .default, staleRule: Self.rule, now: Date())
        XCTAssertTrue(input.fileVaultEncrypted)
        XCTAssertTrue(input.sipEnabled)
    }

    /// Only a control the workspace's policy fails scores; a warning or an ignored control
    /// does not. The bootstrap token is outside the policy.
    func testOnlyAFailingControlScores() {
        var record = statusRecord(fileVault: "UNENCRYPTED", sip: "DISABLED",
                                  firewall: "false", gatekeeper: "DISABLED")
        record.bootstrapToken = "NOT_ESCROWED"
        let policy = SecurityControlPolicy(
            fileVault: .fail, sip: .warning, firewall: .ignore, gatekeeper: .fail)
        let input = RiskScoringService.Input.from(
            record: record, policy: policy, staleRule: Self.rule, now: Date())
        XCTAssertFalse(input.fileVaultEncrypted)
        XCTAssertTrue(input.sipEnabled, "a warning is not a risk point")
        XCTAssertTrue(input.firewallEnabled, "an ignored control is not a risk point")
        XCTAssertFalse(input.gatekeeperEnabled)
        XCTAssertFalse(input.bootstrapEscrowed)

        let atDefault = RiskScoringService.Input.from(
            record: record, policy: .default, staleRule: Self.rule, now: Date())
        XCTAssertFalse(atDefault.sipEnabled)
        XCTAssertFalse(atDefault.firewallEnabled)
    }

    // MARK: - One rating per Mac (the list pill, the page badge, the export and the sort read it)

    /// Invented values, shaped like the `computers` snapshot's: every control on.
    private func healthyMac(daysSinceContact: Int?) -> DeviceInventoryRecord {
        var mac = DeviceInventoryRecord.empty(id: "serial:LAB1", source: "computers.json")
        mac.name = "Lab-Mac-01"
        mac.serial = "LAB1"
        mac.fileVault = "ENCRYPTED"
        mac.sip = "ENABLED"
        mac.firewall = "true"
        mac.gatekeeper = "APP_STORE_AND_IDENTIFIED_DEVELOPERS"
        mac.bootstrapToken = "ESCROWED"
        mac.daysSinceContact = daysSinceContact
        return mac
    }

    func testAMacStaleOverNinetyDaysWithNothingElseWrongIsLowNotCritical() {
        let mac = healthyMac(daysSinceContact: 120)
        XCTAssertEqual(mac.securityGapCount(policy: .default), 0)

        let risk = RiskScoringService.risk(
            for: mac, policy: .default, staleRule: Self.rule, now: Date())
        XCTAssertEqual(risk.triggered.map(\.factor), [.staleOffline])
        XCTAssertEqual(risk.score, 5)
        XCTAssertEqual(risk.level, .low)
    }

    /// Patch failures have their own column and filter; with nothing else wrong they are no
    /// longer a Critical rating of their own.
    func testPatchFailuresAloneAreNotCritical() {
        var mac = healthyMac(daysSinceContact: 2)
        mac.patchFailures = (1...3).map {
            DevicePatchFailure(
                title: "App \($0)", status: "Failed", date: "2026-10-01", latestVersion: "1.0")
        }
        let risk = RiskScoringService.risk(
            for: mac, policy: .default, staleRule: Self.rule, now: Date())
        XCTAssertLessThan(risk.level, .critical)
        XCTAssertTrue(risk.triggered.isEmpty)
    }

    func testTheSecurityAgentFactorReachesTheRating() {
        let down = RiskScoringService.SecurityAgentCheck(
            value: "Missing", connectedValue: "Installed")
        let risk = RiskScoringService.risk(
            for: healthyMac(daysSinceContact: 1), agentCheck: down, policy: .default,
            staleRule: Self.rule, now: Date())
        XCTAssertEqual(risk.triggered.map(\.factor), [.securityAgentDisconnected])
    }

    /// Results that are there and cannot be read are not "no results": nil, which the Devices
    /// list turns into its note that the agent factor is left out, where an empty lookup would
    /// drop the factor from every score unsaid.
    func testAgentResultsThatCannotBeReadAreNotTakenForNone() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory
            .appendingPathComponent("jrc-risk-agent-\(UUID().uuidString)", isDirectory: true)
        let profile = "riskagent"
        try files.createDirectory(
            at: root.appendingPathComponent(profile), withIntermediateDirectories: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
        addTeardownBlock {
            unsetenv("JRC_TEST_WORKSPACES_ROOT")
            try? FileManager.default.removeItem(at: root)
        }
        let dataDir = try WorkspacePaths.dataDir(for: profile)
        let folder = dataDir.appendingPathComponent("ea-results", isDirectory: true)
        let elsewhere = root.appendingPathComponent("elsewhere", isDirectory: true)
        for place in [dataDir, elsewhere] {
            try files.createDirectory(at: place, withIntermediateDirectories: true)
        }
        let rows = Data(#"[{"computer_id":"1","ea_name":"EDR","value":"No"}]"#.utf8)
        let older = "ea-results_20261101T060000.json", newer = "ea-results_20261102T060000.json"
        try rows.write(to: elsewhere.appendingPathComponent(older))
        func lookup() -> [String: String]? {
            RiskScoringService.agentStatusLookup(profile: profile, eaColumn: "EDR")
        }

        XCTAssertEqual(lookup(), [:], "never collected")
        try rows.write(to: folder)
        XCTAssertNil(lookup(), "a plain file where the folder should be")
        try files.removeItem(at: folder)
        try files.createSymbolicLink(at: folder, withDestinationURL: elsewhere)
        XCTAssertNil(lookup(), "a linked folder")
        try files.removeItem(at: folder)
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        try rows.write(to: folder.appendingPathComponent(older))
        XCTAssertEqual(lookup(), ["1": "No"])
        try files.createSymbolicLink(
            at: folder.appendingPathComponent(newer),
            withDestinationURL: elsewhere.appendingPathComponent(older))
        XCTAssertNil(lookup(), "a link newer than the file that reads")
    }
}
