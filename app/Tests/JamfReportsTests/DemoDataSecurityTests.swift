import XCTest
@testable import JamfReports

/// Demo screens must agree with the shared demo facts (`DemoData.swift`,
/// `DemoData+Config.swift`): the 524-Mac fleet, its security controls, macOS
/// versions and compliance bands. A demo number that contradicts another screen
/// reads as a bug in the product, not in the demo.
@MainActor
final class DemoDataSecurityTests: XCTestCase {

    // MARK: - Fleet

    func testFleetIs524DistinctMeridianMacs() {
        let fleet = DemoData.fleetMacs
        XCTAssertEqual(fleet.count, DemoData.totalDevices)
        XCTAssertEqual(Set(fleet.map(\.name)).count, fleet.count)
        XCTAssertEqual(Set(fleet.map(\.serial)).count, fleet.count)
        XCTAssertEqual(Set(fleet.map(\.user)).count, fleet.count)
        XCTAssertEqual(Set(fleet.map(\.jamfID)).count, fleet.count)
        let departments = Set(DemoData.deviceInventory.map(\.department))
        for mac in fleet {
            XCTAssertTrue(mac.name.hasPrefix("MERIDIAN-"), mac.name)
            XCTAssertTrue(mac.email.hasSuffix("@meridian.health"), mac.email)
            XCTAssertEqual(mac.serial.count, 12, mac.serial)
            XCTAssertTrue(departments.contains(mac.department), mac.department)
        }
    }

    func testFleetStartsWithTheInventoryMacs() {
        let inventory = DemoData.deviceInventory
        let head = DemoData.fleetMacs.prefix(inventory.count)
        XCTAssertEqual(head.map(\.name), inventory.map(\.name))
        XCTAssertEqual(head.map(\.serial), inventory.map(\.serial))
        XCTAssertEqual(head.map(\.email), inventory.map(\.email))
    }

    func testFleetRunsTheOverviewsMacOSVersions() {
        var counts: [String: Int] = [:]
        for mac in DemoData.fleetMacs { counts[mac.osVersion, default: 0] += 1 }
        for entry in DemoData.osDistribution {
            XCTAssertEqual(counts[DemoData.osVersionNumber(entry.version)], entry.count,
                           entry.version)
        }
    }

    // MARK: - Offline Outreach

    /// 26 stale Macs (the Overview's Stale card) split 13 / 9 / 4, and the 498
    /// active Macs `activeDevicesTrend` ends on.
    func testOutreachTiersSplitTheFleet() {
        let snapshot = StaleDeviceService.snapshot(from: DemoData.outreachRecords, staleDays: 30)
        XCTAssertEqual(snapshot.totalDevices, DemoData.totalDevices)
        XCTAssertEqual(snapshot.undatedCount, 0, "every demo Mac has a check-in date")
        XCTAssertEqual(snapshot.tierCounts[.recent], 498)
        XCTAssertEqual(snapshot.tierCounts[.offline], 13)
        XCTAssertEqual(snapshot.tierCounts[.inactive], 9)
        XCTAssertEqual(snapshot.tierCounts[.dormant], 4)
        XCTAssertEqual(Double(snapshot.tierCounts[.recent] ?? 0),
                       DemoData.activeDevicesTrend.last)
    }

    func testOutreachContactDatesAreOnOrBeforeTheReferenceDate() {
        let parser = ISO8601DateFormatter()
        for record in DemoData.outreachRecords {
            let date = parser.date(from: record.lastContact)
            XCTAssertNotNil(date, record.lastContact)
            XCTAssertLessThanOrEqual(date ?? .distantFuture, DemoData.referenceDate)
        }
    }

    func testOutreachRecordsAreDeterministic() {
        let names = DemoData.outreachRecords.map(\.name)
        XCTAssertEqual(names, DemoData.fleetMacs.map(\.name))
        XCTAssertEqual(DemoData.fleetMacs[8].name, "MERIDIAN-OA-MBP")
        XCTAssertEqual(DemoData.fleetMacs[8].user, "o.adeyemi")
    }

    // MARK: - Compliance Benchmarks

    func testBenchmarkIsTheConfiguredBaselineOverTheFleet() {
        let snapshot = DemoData.complianceBenchmarksSnapshot
        XCTAssertEqual(snapshot.benchmarks, [DemoData.complianceBaseline])
        XCTAssertEqual(snapshot.totalRules, DemoData.benchmarkRules.count + 1)
        XCTAssertEqual(snapshot.totalDevices, DemoData.totalDevices)
        for rule in snapshot.rules {
            XCTAssertEqual(rule.passed + (rule.failed ?? 0) + rule.unknown,
                           DemoData.totalDevices, rule.rule)
            XCTAssertEqual(rule.devices, DemoData.totalDevices, rule.rule)
        }
    }

    func testBenchmarkRulesAreTheControlsAndTheTopFailingRules() throws {
        let rules = Dictionary(uniqueKeysWithValues:
            DemoData.complianceBenchmarksSnapshot.rules.map { ($0.rule, $0) })
        XCTAssertEqual(rules["system_settings_filevault_enforce"]?.failed, 11)
        XCTAssertEqual(rules["system_settings_firewall_enable"]?.failed, 42)
        XCTAssertEqual(rules["os_gatekeeper_enable"]?.failed, 12)
        XCTAssertEqual(rules["os_sip_enable"]?.failed, 0)
        let secureBoot = try XCTUnwrap(rules[DemoData.unknownBenchmarkRule])
        XCTAssertNil(secureBoot.failed)
        XCTAssertEqual(secureBoot.unknown, DemoData.totalDevices)
        for top in DemoData.topFailingRules {
            XCTAssertEqual(rules[top.ruleID]?.failed, top.fails, top.ruleID)
        }
    }

    /// Each rule fails on as many listed Macs as it counts, and the counters add
    /// up: 213 passing, the Pass band, and 311 failing.
    func testBenchmarkDevicesAgreeWithTheRules() {
        let snapshot = DemoData.complianceBenchmarksSnapshot
        for rule in DemoData.benchmarkRules {
            let failing = DemoData.benchmarkFailures.filter { $0.contains(rule.id) }.count
            XCTAssertEqual(failing, rule.failing, rule.id)
        }
        let devices = snapshot.deviceAggregate
        XCTAssertEqual(devices.passing, DemoData.complianceBands.first?.count)
        XCTAssertEqual(devices.failing, 311)
        XCTAssertEqual(devices.unknown, 0)
        let failedTotal = snapshot.devices.reduce(0) { $0 + ($1.rulesFailed ?? 0) }
        XCTAssertEqual(failedTotal, snapshot.ruleAggregate.failed)
    }

    /// No Mac passes more rules than report a result: the old demo host passed
    /// 5 of 5 while Secure Boot had no result on any Mac.
    func testNoMacPassesARuleWithoutAResult() {
        let evaluated = DemoData.benchmarkRules.count
        for device in DemoData.complianceBenchmarksSnapshot.devices {
            XCTAssertEqual(device.rulesPassed + (device.rulesFailed ?? 0), evaluated,
                           device.device)
            XCTAssertEqual(device.compliance == "100%", device.rulesFailed == 0, device.device)
        }
    }

    func testPercentLabelDropsATrailingZero() {
        XCTAssertEqual(DemoData.percentLabel(482, of: 524), "92%")
        XCTAssertEqual(DemoData.percentLabel(390, of: 524), "74.4%")
        XCTAssertEqual(DemoData.percentLabel(10, of: 11), "90.9%")
        XCTAssertEqual(DemoData.percentLabel(11, of: 11), "100%")
    }

    // MARK: - DDM

    func testDDMIsOnForEveryMacExceptMonterey() {
        let monterey = DemoData.osDistribution.filter { entry in
            ComplianceBandingService.parseOSMajor(DemoData.osVersionNumber(entry.version)) == 12
        }.reduce(0) { $0 + $1.count }
        XCTAssertEqual(monterey, 17)
        XCTAssertEqual(DemoData.ddmFleetMacs.count, DemoData.totalDevices - monterey)
        XCTAssertTrue(DemoData.ddmFleetMacs.allSatisfy { $0.osMajor >= 13 })
        let snapshot = DemoData.ddmDeviceStatusSnapshot
        XCTAssertTrue(snapshot.isDetected)
        XCTAssertEqual(snapshot.records.count, 507)
        XCTAssertEqual(snapshot.ddmReportedCount, 507)
    }

    /// The blueprint and declaration-source rows count the Macs the per-device
    /// sections list, and no blueprint succeeds on more Macs than have DDM.
    func testDDMBlueprintsAgreeWithThePerDeviceScan() throws {
        let platform = DemoData.ddmBlueprintSnapshot
        let devices = DemoData.ddmDeviceStatusSnapshot
        let baseline = try XCTUnwrap(platform.blueprints.first { $0.name == "Baseline Security" })
        let updates = try XCTUnwrap(
            platform.blueprints.first { $0.name == "Software Update Eligibility" })
        XCTAssertEqual(baseline.failed, 12)
        XCTAssertEqual(updates.failed, 42)
        for blueprint in [baseline, updates] {
            let total = (blueprint.succeeded ?? 0) + (blueprint.failed ?? 0)
            XCTAssertEqual(total, 507, blueprint.name)
            let source = try XCTUnwrap(
                platform.declarations.first { $0.source == blueprint.name })
            XCTAssertEqual(source.devices, 507)
            XCTAssertEqual(source.successful, blueprint.succeeded)
            XCTAssertEqual(source.unsuccessful, blueprint.failed)
        }
        let byIdentifier = Dictionary(uniqueKeysWithValues:
            devices.byIdentifier.map { ($0.identifier, $0) })
        XCTAssertEqual(byIdentifier["com.meridian.baseline.legacy-profile"]?.invalid, 12)
        XCTAssertEqual(byIdentifier["com.meridian.softwareupdate.enforcement"]?.inactive, 42)
        XCTAssertEqual(devices.failingDeclarationCount, 12, "invalid only; inactive is a state")
    }

    func testDDMUpdatesArePendingOnTheOlderSequoiaRelease() {
        let snapshot = DemoData.ddmDeviceStatusSnapshot
        XCTAssertEqual(snapshot.pendingVersions.map { $0.version }, ["15.4"])
        XCTAssertEqual(snapshot.pendingVersions.first?.devices.count, 98)
        XCTAssertEqual(snapshot.failureReasons.map { $0.devices.count }, [28, 14])
    }

    // MARK: - Health Audit

    func testAuditFindingsCountTheControlGapsAndStaleMacs() {
        let findings = Dictionary(uniqueKeysWithValues:
            DemoData.auditFindings.map { ($0.name, $0) })
        let controls = DemoData.securityControls
        XCTAssertEqual(findings["Computers without FileVault"]?.affected,
                       controls.total - controls.fileVault)
        XCTAssertEqual(findings["Computers without FileVault"]?.severity, "CRITICAL")
        XCTAssertEqual(findings["Firewall disabled"]?.affected, 42)
        XCTAssertEqual(findings["Gatekeeper disabled"]?.affected, 12)
        let stale = findings["Stale computers (>30 days since check-in)"]
        XCTAssertEqual(stale?.affected, 26)
        XCTAssertEqual(Double(stale?.affected ?? 0),
                       Double(DemoData.totalDevices) - (DemoData.activeDevicesTrend.last ?? 0))
        XCTAssertEqual(DemoData.auditFindings.filter { $0.severity == "WARNING" }.count, 3)
    }

    func testAuditDemoRunsPrecedeTheReferenceDate() throws {
        XCTAssertLessThan(DemoData.auditRunDate, DemoData.referenceDate)
        XCTAssertLessThan(DemoData.groupAnalysisRunDate, DemoData.referenceDate)
        XCTAssertTrue(DemoData.duplicateSerialsSnapshot.isDetected)
        XCTAssertTrue(DemoData.duplicateSerialsSnapshot.groups.isEmpty)
        for group in DemoData.unusedGroups {
            XCTAssertNotNil(Int(group.id), group.id)
            XCTAssertLessThan(try XCTUnwrap(group.memberCount, group.id), DemoData.totalDevices)
        }
    }

    // MARK: - Extension Attributes

    func testExtensionAttributesCoverTheFleet() {
        let snapshot = ExtensionAttributesView.demoSnapshot
        XCTAssertEqual(snapshot.totalDevices, DemoData.totalDevices)
        XCTAssertTrue(snapshot.coverage.allSatisfy {
            $0.totalDevices == DemoData.totalDevices && $0.populatedDevices <= $0.totalDevices
        })
        let coverage = Dictionary(uniqueKeysWithValues:
            snapshot.coverage.map { ($0.eaName, $0.populatedDevices) })
        XCTAssertEqual(coverage["FileVault Status"], DemoData.totalDevices)
        XCTAssertEqual(coverage["CrowdStrike Status"], DemoData.securityAgents.first?.installed)
        XCTAssertEqual(coverage["CrowdStrike Status"], 506)
        let crowdStrike = snapshot.definitions.first { $0.name == "CrowdStrike Status" }
        XCTAssertEqual(crowdStrike?.enabled, true)
    }

    /// Each value distribution adds up to the Macs its attribute covers, and
    /// FileVault splits as the Security Posture screen counts it.
    func testExtensionAttributeDistributionsMatchTheirCoverage() {
        let snapshot = ExtensionAttributesView.demoSnapshot
        let coverage = Dictionary(uniqueKeysWithValues:
            snapshot.coverage.map { ($0.eaName, $0.populatedDevices) })
        for distribution in snapshot.valueDistributions {
            let total = distribution.top.reduce(distribution.otherCount) { $0 + $1.count }
            XCTAssertEqual(total, coverage[distribution.eaName], distribution.eaName)
        }
        let fileVault = snapshot.valueDistributions.first { $0.eaName == "FileVault Status" }
        XCTAssertEqual(fileVault?.top.map(\.count), [513, 11])
        XCTAssertLessThanOrEqual(snapshot.snapshotDate ?? .distantFuture, DemoData.referenceDate)
    }

    // MARK: - Jamf Protect

    /// Every tile and bar counts the rows the screen lists. The old demo left the arrays
    /// empty and drew rows separately, so the High Alerts tile vanished beside 8 alerts.
    func testProtectCountsComeFromItsRows() {
        let snapshot = DemoData.protectSnapshot
        XCTAssertEqual(snapshot.computers.count,
                       DemoData.totalDevices - DemoData.protectGapMacs.count)
        XCTAssertEqual(snapshot.totalComputers, snapshot.computers.count)
        XCTAssertEqual(snapshot.alerts.count, 8)
        XCTAssertEqual(snapshot.highAlerts + snapshot.mediumAlerts + snapshot.lowAlerts
            + snapshot.informationalAlerts, snapshot.openAlertCount)
        XCTAssertEqual(snapshot.openAlertCount, 3, "five of the eight are Resolved or AutoResolved")
        XCTAssertEqual(snapshot.highAlerts, 2)
        // The 12 hand-written agents hold the offline, behind and unreported ones; the rest of the
        // fleet runs the current agent.
        let total = snapshot.computers.count
        XCTAssertEqual(snapshot.webProtectionActiveCount, total - 2)
        XCTAssertEqual(snapshot.fullDiskAccessCount, total - 3)
        XCTAssertEqual(snapshot.connectedCount, total - 2)
        let versions = ProtectDashboardService.agentVersionDistribution(snapshot.computers)
        XCTAssertEqual(versions.map { $0.count }, [total - 4, 3, 1])
    }

    /// The pilot's Macs are fleet Macs on the fleet's macOS versions; every alert
    /// is on one of them and precedes the reference date; the offline agents last
    /// connected after their own alerts.
    func testProtectRowsFitTheFleetAndTheDemoDate() throws {
        let snapshot = DemoData.protectSnapshot
        let parser = ISO8601DateFormatter()
        let hosts = Set(snapshot.computers.compactMap(\.hostName))
        XCTAssertTrue(hosts.isSubset(of: Set(DemoData.fleetMacs.map(\.name))))
        let versions = Set(DemoData.osDistribution.map {
            "macOS " + DemoData.osVersionNumber($0.version)
        })
        for alert in snapshot.alerts {
            let host = try XCTUnwrap(alert.hostName)
            XCTAssertTrue(hosts.contains(host), host)
            let created = try XCTUnwrap(parser.date(from: alert.created ?? ""))
            XCTAssertLessThan(created, DemoData.referenceDate)
        }
        for computer in snapshot.computers {
            XCTAssertTrue(versions.contains(computer.osString ?? ""), computer.osString ?? "")
            let seen = try XCTUnwrap(parser.date(from: computer.lastConnection ?? ""))
            XCTAssertLessThan(seen, DemoData.referenceDate)
            guard !ProtectDashboardService.isConnected(computer.connectionStatus) else { continue }
            let alertDates = snapshot.alerts
                .filter { $0.hostName == computer.hostName }
                .compactMap { parser.date(from: $0.created ?? "") }
            let lastAlert = try XCTUnwrap(alertDates.max())
            XCTAssertGreaterThan(seen, lastAlert, computer.hostName ?? "")
        }
    }

    /// The Protect screen's "Jamf Pro match" card: every Protect computer is one of the fleet's
    /// 524 Macs, matched by serial, and only the deliberate gaps have no Protect record.
    func testProtectMatchesTheFleetBySerial() {
        let match = ProtectProCorrelation.build(
            protect: DemoData.protectSnapshot.computers, pro: DemoData.outreachRecords)
        XCTAssertEqual(Set(DemoData.fleetMacs.map(\.serial)).count, DemoData.totalDevices)
        let protectCount = DemoData.totalDevices - DemoData.protectGapMacs.count
        XCTAssertEqual(match.protectCount, protectCount)
        XCTAssertEqual(match.matched, protectCount)
        XCTAssertTrue(match.notInPro.isEmpty)
        XCTAssertEqual(match.ambiguous + match.noIdentifier, 0)
        XCTAssertEqual(Set(match.proWithoutProtect.map(\.id)), DemoData.protectGapMacs)
        XCTAssertEqual(ProtectView.matchSummary(match),
                       "\(protectCount) of \(protectCount) Protect computers match a Jamf Pro "
                           + "computer.")
    }

    // MARK: - Security Posture

    func testSecurityPostureCountsTheFleetsControls() {
        let snapshot = DemoData.securityPostureSnapshot
        let controls = DemoData.securityControls
        XCTAssertEqual(snapshot.totalDevices, DemoData.totalDevices)
        XCTAssertEqual(snapshot.fileVaultEncrypted, controls.fileVault)
        XCTAssertEqual(snapshot.sipEnabled, controls.sip)
        XCTAssertEqual(snapshot.firewallEnabled, controls.firewall)
        XCTAssertEqual(snapshot.gatekeeperEnabled, controls.gatekeeper)
        XCTAssertLessThanOrEqual(snapshot.snapshotDate ?? .distantFuture, DemoData.referenceDate)
    }

    func testSecurityPostureDonutIsTheOverviewDistribution() {
        let versions = DemoData.securityPostureSnapshot.osVersions
        XCTAssertEqual(versions.map(\.osVersion), ["15.4", "15.3.2", "14.7.4", "13.7.6", "12.7.6"])
        XCTAssertEqual(versions.map(\.count), DemoData.osDistribution.map(\.count))
        XCTAssertEqual(versions.reduce(0) { $0 + $1.count }, DemoData.totalDevices)
    }

    /// P0 is the FileVault, SIP and Firewall gaps, P1 the Gatekeeper gaps.
    func testSecurityPostureActionItems() {
        let controls = DemoData.securityControls
        let p0 = (controls.total - controls.fileVault) + (controls.total - controls.sip)
            + (controls.total - controls.firewall)
        XCTAssertEqual(p0, 53)
        XCTAssertEqual(controls.total - controls.gatekeeper, 12)
        let fleet = DemoData.securityPostureSnapshot.fleetCounts
        XCTAssertEqual(fleet.p0, p0)
        XCTAssertEqual(fleet.p1, 12)
        XCTAssertEqual(fleet.totalDevices, DemoData.totalDevices)
        XCTAssertEqual(DemoData.securityPostureSnapshot.policy, .default)
    }

    /// The ring's value over the default factors: the demo measures the four controls
    /// (513, 524, 482 and 512 of 524 Macs) and nothing else, so (97.9 x 15 + 100 x 10
    /// + 92.0 x 10 + 97.7 x 5) / 40 = 3876.9 / 40 = 96.9. The Overview's Security Score
    /// card ends on `DemoData.trends[.securityScore]`, which should match it.
    func testSecurityScoreRingWithDefaultFactors() throws {
        let snapshot = DemoData.securityPostureSnapshot
        let score = SecurityScoreCalculator.score(
            factors: snapshot.scoreFactors, measures: snapshot.scoreMeasures)
        XCTAssertEqual(score.value, 96.9, accuracy: 0.001)
        XCTAssertEqual(score.grade, .aPlus)
        XCTAssertEqual(score.available.map(\.id), ["filevault", "sip", "firewall", "gatekeeper"])
        XCTAssertEqual(snapshot.scoreFactors, SecurityScoreFactor.nativeDefaults)
        XCTAssertEqual(DemoData.securityScoreValue, score.value)
        let overviewScore = try XCTUnwrap(DemoData.trends[.securityScore]?.last)
        XCTAssertEqual(overviewScore, score.value, accuracy: 0.05)
    }

    /// The SIP, Firewall and Gatekeeper cards end on the shares of the 524 Macs
    /// the Security Posture screen counts (100.0, 482 of 524, 512 of 524), and
    /// no earlier week claims more than the whole fleet.
    func testSecurityControlTrendsEndOnTheFleetsShares() throws {
        let controls = DemoData.securityControls
        XCTAssertEqual(controls.total, DemoData.totalDevices)
        let expected: [(TrendSeries.Metric, Int, Double)] = [
            (.sip, controls.sip, 100.0),
            (.firewall, controls.firewall, 92.0),
            (.gatekeeper, controls.gatekeeper, 97.7),
        ]
        for (metric, count, share) in expected {
            let series = try XCTUnwrap(DemoData.trends[metric], "\(metric)")
            XCTAssertEqual(series.count, DemoData.totalDevicesTrend.count, "\(metric)")
            XCTAssertEqual(series.last, share, "\(metric)")
            XCTAssertEqual(
                series.last ?? 0, Double(count) / Double(controls.total) * 100,
                accuracy: 0.05, "\(metric)")
            XCTAssertTrue(series.allSatisfy { $0 <= 100 }, "\(metric) exceeds the fleet")
        }
    }

    // MARK: - Compliance Posture

    /// The first donut is the configured benchmark, banded as the Overview's
    /// compliance bands with the 22 Macs that report no count as No Data.
    func testConfiguredBaselineIsTheOverviewsBands() throws {
        let baseline = try XCTUnwrap(DemoData.complianceBaselineResults.first)
        XCTAssertEqual(baseline.name, DemoData.complianceBaseline)
        XCTAssertEqual(baseline.totalDevices, DemoData.totalDevices)
        XCTAssertEqual(baseline.noDataCount, 22)
        XCTAssertEqual(baseline.devicesWithData, 502)
        XCTAssertEqual(Array(baseline.bands.prefix(5).map(\.count)),
                       DemoData.complianceBands.map(\.count))
        XCTAssertEqual(baseline.bands.last?.count, 22, "No Data is the last band")
        XCTAssertEqual(String(format: "%.1f", baseline.compliancePct ?? 0), "42.4")
    }

    func testSTIGBaselineCoversTheWholeFleet() throws {
        let stig = try XCTUnwrap(DemoData.complianceBaselineResults.last)
        XCTAssertEqual(stig.name, "DISA STIG")
        XCTAssertEqual(stig.totalDevices, DemoData.totalDevices)
        XCTAssertEqual(stig.noDataCount, 0)
        XCTAssertEqual(stig.bands.map(\.count), [304, 96, 64, 32, 28, 0])
        XCTAssertEqual(String(format: "%.1f", stig.compliancePct ?? 0), "58.0")
    }

    func testControlGapsAreTheComplementsOfTheSecurityControls() {
        let gaps = DemoData.compliancePostureSnapshot.controlGaps
        XCTAssertEqual(gaps.map(\.control), ["Firewall", "Gatekeeper", "FileVault", "SIP"])
        XCTAssertEqual(gaps.map(\.failingDevices), [42, 12, 11, 0])
        XCTAssertTrue(gaps.allSatisfy { $0.totalDevices == DemoData.totalDevices })
    }

    /// Each macOS major version holds the Macs the Overview's distribution gives
    /// it, and the per-Mac gaps add up to the control bars.
    func testPerOSBreakdownMatchesTheDistributionAndTheGaps() {
        let snapshot = DemoData.compliancePostureSnapshot
        var expected: [Int: Int] = [:]
        for entry in DemoData.osDistribution {
            let version = DemoData.osVersionNumber(entry.version)
            let major = ComplianceBandingService.parseOSMajor(version) ?? 0
            expected[major, default: 0] += entry.count
        }
        let perOS = Dictionary(uniqueKeysWithValues: snapshot.perOSMajor.map { row in
            (row.osMajor, row.bands.reduce(0) { $0 + $1.count })
        })
        XCTAssertEqual(perOS, expected)
        XCTAssertEqual(expected, [15: 385, 14: 84, 13: 38, 12: 17])

        let gapTotal = DemoData.controlGapsByOSMajor.reduce(0) { total, row in
            total + row.macsByGapCount.enumerated().reduce(0) { $0 + $1.offset * $1.element }
        }
        XCTAssertEqual(gapTotal, snapshot.controlGaps.reduce(0) { $0 + $1.failingDevices })
        XCTAssertEqual(snapshot.totalDevices, DemoData.totalDevices)
    }

    // MARK: - Security Cloud

    private let prod = "meridian-prod"

    private func demoStore(_ workspace: String) -> WorkspaceStore {
        let store = WorkspaceStore(
            demoMode: true, tickerRegistrar: StubTickerRegistrar(), jamfCLIProfileNames: { [] })
        store.setProfile(workspace)
        return store
    }

    /// Every UDID the demo's Macs and mobile devices carry, lower-cased as Security Cloud
    /// writes an `externalId`.
    private var demoUDIDs: Set<String> {
        let macs = DemoData.outreachRecords.compactMap(\.udid)
        let mobile = DemoData.makeDemoSnapshot().richDevices.compactMap { $0.general?.udid }
        return Set((macs + mobile).map { $0.lowercased() })
    }

    func testDemoDevicesCarryDistinctUDIDs() {
        let macs = DemoData.outreachRecords.compactMap(\.udid)
        XCTAssertEqual(macs.count, DemoData.totalDevices)
        XCTAssertEqual(Set(macs).count, macs.count)
        let inventory = DemoData.deviceSnapshot.devices
        XCTAssertEqual(inventory.map(\.udid), DemoData.outreachRecords.prefix(inventory.count).map(\.udid),
                       "the Devices store's Macs are the fleet's first Macs, with the same UDIDs")
        let mobile = DemoData.makeDemoSnapshot().richDevices.compactMap { $0.general?.udid }
        XCTAssertEqual(Set(mobile).count, DemoData.mobileDeviceCount)
        XCTAssertTrue(Set(macs).isDisjoint(with: mobile))
    }

    func testDemoRiskListIsDecodedRowsOfEveryKindTheJoinCounts() throws {
        let rows = DemoData.securityRiskRows
        XCTAssertGreaterThan(rows.count, DemoData.totalDevices / 2)
        XCTAssertTrue(rows.allSatisfy { $0.lastDnsTraffic.map { $0 <= DemoData.referenceDate } ?? true })
        let correlation = SecurityCloudCorrelation.build(
            rows: rows,
            inventory: DemoData.outreachRecords
                + DemoData.makeDemoSnapshot().richDevices.map {
                    SecurityCloudCorrelation.udidRecord($0.general?.udid, source: "mobile")
                })
        XCTAssertGreaterThan(correlation.matched, 0)
        XCTAssertEqual(correlation.noIdentifier, 1, "one row with no externalId")
        XCTAssertEqual(correlation.duplicates, 1, "an older row of the first Mac")
        XCTAssertEqual(correlation.otherPlatformRows, 3, "three Android rows")
        XCTAssertLessThan(correlation.matched, correlation.identified - correlation.duplicates,
                          "rows no device has stay unmatched")
        let rowIDs = Set(rows.compactMap { $0.externalId?.lowercased() })
        XCTAssertTrue(DemoData.outreachRecords.contains { !rowIDs.contains($0.udid?.lowercased() ?? "") },
                      "some Macs have no row")
        XCTAssertTrue(DemoData.deviceSnapshot.devices.contains {
            !rowIDs.contains($0.udid?.lowercased() ?? "")
        }, "one of the Devices screen's Macs has no row")
        let categories = Set(rows.compactMap { $0.riskCategory })
        XCTAssertEqual(categories, ["HIGH", "MEDIUM", "LOW", "SECURE"])
    }

    func testLargestDemoWorkspaceHasASeriesForEachSecurityCloudMetric() throws {
        let series = DemoData.trends(for: prod)
        let newest = try XCTUnwrap(DemoData.fleetSummaries(for: prod).last)
        for metric in TrendSeries.Metric.securityCloudMetrics {
            let values = try XCTUnwrap(series[metric], "\(metric)")
            XCTAssertEqual(values.count, DemoData.trendDates.count, "\(metric)")
            XCTAssertEqual(values.last, TrendStore.environmentValue(metric, in: newest),
                           "\(metric) ends on the newest day's figure")
            XCTAssertTrue(values.allSatisfy { $0 >= 0 }, "\(metric)")
        }
        XCTAssertTrue(try XCTUnwrap(series[.securityCloudMatched]).allSatisfy { $0 <= 100 })
        XCTAssertTrue(demoStore(prod).isOffered(.securityCloudHighRisk))
    }

    func testLargestDemoMediumSeriesEndsOnTheDemoRiskListsMediumCount() throws {
        let series = try XCTUnwrap(DemoData.trends(for: prod)[.securityCloudMediumRisk])
        let mediums = DemoData.securityRiskRows.filter { $0.riskCategory == "MEDIUM" }.count
        XCTAssertGreaterThan(mediums, 0, "the demo risk list has a Medium row")
        XCTAssertEqual(series.count, DemoData.trendDates.count)
        XCTAssertEqual(series.last, Double(mediums))
        XCTAssertTrue(demoStore(prod).isOffered(.securityCloudMediumRisk))
        XCTAssertNil(DemoData.trends(for: "meridian-msp")[.securityCloudMediumRisk])
    }

    func testNewestSummaryFiguresEqualTheDemoRiskList() throws {
        let rows = DemoData.securityRiskRows
        let newest = try XCTUnwrap(DemoData.fleetSummaries(for: prod).last)
        XCTAssertEqual(newest.securityCloudDeviceCount, rows.count)
        XCTAssertEqual(newest.securityCloudRiskCounts, SecurityRiskRow.riskCounts(rows))
        XCTAssertEqual(newest.securityCloudRiskCounts?["high"],
                       rows.filter { $0.riskCategory == "HIGH" }.count)
        // The share by set arithmetic over the UDIDs, independent of the calculator.
        let ids = rows.compactMap { $0.externalId?.lowercased() }
        let matched = Set(ids).intersection(demoUDIDs).count
        let share = try XCTUnwrap(newest.securityCloudMatched)
        XCTAssertEqual(share.met, matched)
        XCTAssertEqual(share.of, Set(ids).count, "a device counts once")
        XCTAssertEqual(DemoData.securityCloudFigures(for: prod, scope: .whole)?.count, rows.count)
        let older = DemoData.fleetSummaries(for: prod).dropLast().last
        XCTAssertNotNil(older?.securityCloudDeviceCount, "the days just before it step back")
        XCTAssertLessThan(older?.securityCloudDeviceCount ?? .max, rows.count)
        XCTAssertEqual(older?.securityCloudRiskCounts?.values.reduce(0, +),
                       older?.securityCloudDeviceCount, "each day's risk counts sum to its count")
    }

    func testOtherDemoWorkspacesOfferNoSecurityCloudMetric() {
        for workspace in ["meridian-sandbox", "meridian-msp", "meridianedu"] {
            let store = demoStore(workspace)
            for metric in TrendSeries.Metric.securityCloudMetrics {
                XCTAssertFalse(store.isOffered(metric), "\(workspace) \(metric)")
                XCTAssertNil(DemoData.trends(for: workspace)[metric], "\(workspace) \(metric)")
            }
            XCTAssertNil(DemoData.fleetSummaries(for: workspace).last?.securityCloudDeviceCount)
        }
    }
}
