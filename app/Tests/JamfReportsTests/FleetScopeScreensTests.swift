import Foundation
import XCTest
@testable import JamfReports

/// The screen services over the fleet-scope fixture (30 Macs: 4 unmanaged; 10 mobile devices, 2
/// unmanaged): with the switch on each reads the kept devices the summary and the Devices list
/// count, and with it off each reads what it read before the scope existed.
@MainActor
final class FleetScopeScreensTests: XCTestCase {

    private let profile = "fleetscopescreens"

    /// With config.yaml unread the agent and baseline names are unknown, not absent: "no agent has
    /// this name" would sit beside the card's own sentence that the file could not be read.
    func testAnUnreadConfigIsNotReportedAsNoAgentOrBaseline() {
        let policy = SecurityControlPolicy.default
        let agent = SecurityScoreFactor(.agent, weight: 5, target: "Falcon")
        let mscp = SecurityScoreFactor(.mscp, weight: 5)
        let unread = ScoreFactorsSnapshot(unread: .config)
        let ok = PercentFormat.standard
        for factor in [agent, mscp] {
            XCTAssertEqual(
                ScoreFactorsCard.status(of: factor, snapshot: unread, policy: policy, format: ok),
                L("Could not be read"))
        }
        let readable = ScoreFactorsSnapshot()
        XCTAssertEqual(
            ScoreFactorsCard.status(of: agent, snapshot: readable, policy: policy, format: ok),
            L("Not counted: no security agent has this name"))
        XCTAssertEqual(
            ScoreFactorsCard.status(of: mscp, snapshot: readable, policy: policy, format: ok),
            L("Not counted: no mSCP baseline is configured"))
        let dataUnread = ScoreFactorsSnapshot(unread: .data)
        XCTAssertEqual(
            ScoreFactorsCard.status(of: agent, snapshot: dataUnread, policy: policy, format: ok),
            L("Not counted: no security agent has this name"))
    }
    private nonisolated(unsafe) var workspace: URL!
    private nonisolated(unsafe) var dataDir: URL!
    private nonisolated static let day: Date = {
        var parts = DateComponents()
        parts.year = 2026; parts.month = 12; parts.day = 17; parts.hour = 12
        return Calendar.current.date(from: parts) ?? Date()
    }()
    private static let on = FleetScope(excludesUnmanaged: true)
    private nonisolated static let configText = "devices:\n  exclude_unmanaged: true\n"

    override func setUpWithError() throws {
        try super.setUpWithError()
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("JRC-ScopeScreens-\(UUID().uuidString)", isDirectory: true)
        let workspaces = root.appendingPathComponent("Jamf-Reports", isDirectory: true)
        workspace = workspaces.appendingPathComponent(profile, isDirectory: true)
        dataDir = workspace.appendingPathComponent("jamf-cli-data", isDirectory: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", workspaces.path, 1)
        addTeardownBlock {
            unsetenv("JRC_TEST_WORKSPACES_ROOT")
            try? FileManager.default.removeItem(at: root)
        }
        let stamp = GoldenFleetClock.stamp(Self.day.addingTimeInterval(-3600))
        for kind in ["computers", "device-compliance", "security", "ea-results", "overview",
                     "mobile-devices-list"] {
            let target = dataDir.appendingPathComponent(kind, isDirectory: true)
            try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
            try FileManager.default.copyItem(
                at: TestFixtures.dir("fleet-scope/\(kind)/\(kind).json"),
                to: target.appendingPathComponent("\(kind)_\(stamp).json"))
        }
        // The posture service reads the workspace's config for its score factors, as the
        // engine's summary below does.
        try Self.configText.write(
            to: workspace.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
    }

    private func summary(exclude: Bool) throws -> DailySummary {
        let config = try ConfigLoader.loadFromString(exclude ? Self.configText : "")
        let summaries = workspace.appendingPathComponent("summaries-\(exclude)")
        try? FileManager.default.removeItem(at: summaries)
        let engine = ReportEngine(config: config, dataDir: dataDir)
        XCTAssertEqual(
            engine.emitSummaryJSON(
                summariesDir: summaries,
                liveKinds: ["computers", "security", "mobile-devices-list"], day: Self.day),
            .wrote)
        let file = summaries.appendingPathComponent(
            "summary_\(SummaryJSONParser.dateFormatter.string(from: Self.day)).json")
        return try SummaryJSONParser.decode(Data(contentsOf: file))
    }

    // MARK: - Security Posture

    func testTheScoreFactorsCardSaysWhatItsSharesLeaveOut() {
        // setUp saved the switch on in this workspace's config.yaml.
        let note = ScoreFactorsSnapshot.load(profile: profile).scopeNote
        XCTAssertEqual(note?.sentences.first, "4 unmanaged Macs are left out of these figures.")
    }

    /// Every screen that reads the saved scope shows the unreadable-config note, including the
    /// card whose own config read failed first: it used to return before it read the scope.
    func testTheScoreFactorsCardStillSaysWhenConfigYamlCannotBeRead() throws {
        // A folder where the file belongs is not a regular file: neither reader can open it.
        let file = workspace.appendingPathComponent("config.yaml")
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
        XCTAssertTrue(FleetScope.load(profile: profile).unreadable, "set up: config.yaml is unreadable")
        let snapshot = ScoreFactorsSnapshot.load(profile: profile)
        XCTAssertEqual(
            snapshot.scopeNote?.sentences, ["Unmanaged Macs could not be counted this run."])
        XCTAssertTrue(snapshot.agents.isEmpty, "nothing else was read from the file")
        XCTAssertEqual(snapshot.unread, .config, "the card keeps its edits off")
        XCTAssertEqual(
            ScoreFactorsCard.unreadSentence(.config),
            "config.yaml could not be read, so the shares and the Unmanaged devices setting are "
            + "not shown and the factors cannot be edited until it can.")
    }

    /// A config.yaml that is a link out of the workspace, a dangling link or a hard link is
    /// refused by the loader, so the card's snapshot decodes nothing from what it leads to, the
    /// agents included.
    func testTheScoreFactorsCardDecodesNothingThroughALinkOutOfTheWorkspace() throws {
        let outside = workspace.deletingLastPathComponent()
            .appendingPathComponent("outside-config.yaml")
        try (Self.configText + "security_agents:\n  - name: Falcon\n    column: Falcon\n    connected_value: Yes\n")
            .write(to: outside, atomically: true, encoding: .utf8)
        let file = workspace.appendingPathComponent("config.yaml")
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: outside)
        XCTAssertTrue(FleetScope.load(profile: profile).unreadable, "set up: the scope refuses it")
        func assertNothingDecoded(_ what: String) {
            let snapshot = ScoreFactorsSnapshot.load(profile: profile)
            XCTAssertTrue(snapshot.agents.isEmpty, "\(what): nothing was decoded from the target")
            XCTAssertEqual(
                snapshot.scopeNote?.sentences, ["Unmanaged Macs could not be counted this run."])
        }
        assertNothingDecoded("a link to a file")
        try FileManager.default.removeItem(at: outside)
        assertNothingDecoded("a dangling link")
        try FileManager.default.removeItem(at: file)
        try (Self.configText + "security_agents:\n  - name: Falcon\n    column: Falcon\n    connected_value: Yes\n")
            .write(to: outside, atomically: true, encoding: .utf8)
        try FileManager.default.linkItem(at: outside, to: file)
        assertNothingDecoded("a hard link")
    }

    /// A config.yaml that does not decode, switch on or off, is one the card could not read: it
    /// says so and lists nothing. The scope and the rows come from the one decode, so there is no
    /// state in which the scope read and the rows did not.
    func testTheScoreFactorsCardSaysSoWhenConfigYamlDoesNotDecodeWithTheSwitchOff() throws {
        try "devices:\n  exclude_unmanaged: false\nthresholds: not-a-mapping\n".write(
            to: workspace.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
        let snapshot = ScoreFactorsSnapshot.load(profile: profile)
        XCTAssertEqual(
            snapshot.scopeNote?.sentences, ["Unmanaged Macs could not be counted this run."])
        XCTAssertTrue(snapshot.agents.isEmpty)
    }

    /// A config.yaml that reads, with the switch on, but whose data folder is refused: the card
    /// has no share to show, and says the Macs could not be counted instead of nothing.
    func testTheScoreFactorsCardSaysSoWhenTheSharesCannotBeReadWithTheSwitchOn() throws {
        try (Self.configText + "jamf_cli:\n  data_dir: /private/etc\n" + """
            thresholds:
              stale_basis: [inventory]
            compliance:
              enabled: true
              baselines:
                - name: cis_lvl1
                  failures_count_column: Failures

            """).write(
            to: workspace.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
        let scope = FleetScope.load(profile: profile)
        XCTAssertFalse(scope.unreadable, "set up: the file reads")
        XCTAssertTrue(scope.excludesUnmanaged, "set up: the switch is on")
        XCTAssertThrowsError(try WorkspacePaths.dataDir(for: profile), "set up: the folder is refused")
        let snapshot = ScoreFactorsSnapshot.load(profile: profile)
        XCTAssertEqual(
            snapshot.scopeNote?.sentences, ["Unmanaged Macs could not be counted this run."])
        XCTAssertEqual(snapshot.unread, .data, "the card says so, with its own sentence")
        // The file read, so the list is built from it: a first edit keeps the baseline factor.
        XCTAssertEqual(snapshot.baselines, ["cis_lvl1"], "the config's baselines are kept")
        // No share was counted, so no rule was applied: the saved setting is not copied over.
        XCTAssertEqual(snapshot.staleBasis, StaleBasis.default)
        let checkedIn = SecurityScoreFactor(.checkedIn, weight: 1)
        XCTAssertEqual(
            ScoreFactorsCard.label(of: checkedIn, snapshot: snapshot),
            "Checked in recently", "the row names no rule")
        // With the switch off there is no note, and the card still says the shares are missing.
        try "jamf_cli:\n  data_dir: /private/etc\n".write(
            to: workspace.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
        let off = ScoreFactorsSnapshot.load(profile: profile)
        XCTAssertNil(off.scopeNote)
        XCTAssertEqual(off.unread, .data)
    }

    /// A workspace with no config.yaml yet has nothing unread: its card stays editable.
    func testTheScoreFactorsCardHasNothingUnreadWithoutAConfigFile() throws {
        try FileManager.default.removeItem(at: workspace.appendingPathComponent("config.yaml"))
        XCTAssertNil(ScoreFactorsSnapshot.load(profile: profile).unread)
    }

    func testSecurityPostureCountsTheKeptMacsAndScoresAsTheSummaryDoes() throws {
        let kept = try summary(exclude: true)
        let posture = SecurityPostureService.load(profile: profile, scope: Self.on)
        XCTAssertEqual(posture.totalDevices, 26)
        XCTAssertEqual(posture.totalDevices, kept.totalDevices)
        XCTAssertEqual(posture.wholeFleetCounts?.totalDevices, 30, "P0 and P1 count every Mac")
        let sip = try XCTUnwrap(posture.sipEnabled)
        XCTAssertEqual(
            try XCTUnwrap(kept.sipPct), Double(sip) / 26 * 100, accuracy: 0.11,
            "the tile and summary.json take the share over the same Macs")
        let score = SecurityScoreCalculator.score(
            factors: posture.scoreFactors, measures: posture.scoreMeasures)
        XCTAssertEqual(try XCTUnwrap(kept.securityScore), score.value, accuracy: 0.001)
    }

    /// The exposure count and the version chart come from the `os_version` rows, an aggregate
    /// over every Mac, so the headline and the export footnote count against the rows' own sum:
    /// "28 of 26 Macs" is what the kept total says, and a managed-only report holds fewer Macs
    /// than the run's whole fleet.
    func testTheVersionRowsAreCountedAgainstTheMacsTheyCover() throws {
        var managedOnly = SecurityPostureService.Snapshot(
            totalDevices: 20, fileVaultEncrypted: nil, sipEnabled: nil, firewallEnabled: nil,
            gatekeeperEnabled: nil,
            osVersions: [
                .init(osVersion: "26.1", count: 18, pct: 69.2),
                .init(osVersion: "15.7", count: 8, pct: 30.8),
            ], sourceFile: nil, snapshotDate: nil)
        managedOnly.wholeFleetMacs = 66
        XCTAssertEqual(
            SecurityPostureView.versionRowsTotal(managedOnly), 26,
            "the rows' own sum, not the run's whole fleet of 66 or the kept 20")

        let scoped = SecurityPostureService.load(profile: profile, scope: Self.on)
        XCTAssertEqual(scoped.totalDevices, 26, "set up: the shares count the kept Macs")
        XCTAssertEqual(SecurityPostureView.versionRowsTotal(scoped), 29, "the rows' own sum")
        XCTAssertEqual(
            SecurityPostureView.osFootnote(
                hasTotal: scoped.hasTotal, total: SecurityPostureView.versionRowsTotal(scoped),
                demo: false),
            "Source: pro report security · 29 devices")
        let off = SecurityPostureService.load(profile: profile, scope: .whole)
        XCTAssertEqual(SecurityPostureView.versionRowsTotal(off), 29)
        XCTAssertEqual(SecurityPostureView.versionRowsTotal(.empty), 0)
    }

    func testSecurityPostureWithTheSwitchOffIsTheUnscopedRead() throws {
        let unscoped = SecurityPostureService.load(profile: profile)
        let off = SecurityPostureService.load(profile: profile, scope: .whole)
        XCTAssertEqual(off, unscoped)
        XCTAssertEqual(off.totalDevices, 30)
        XCTAssertNil(off.wholeFleetCounts)
        XCTAssertEqual(off.actionCounts, off.fleetCounts)
        let whole = try summary(exclude: false)
        XCTAssertEqual(whole.totalDevices, 30)
        let score = SecurityScoreCalculator.score(
            factors: off.scoreFactors, measures: off.scoreMeasures)
        XCTAssertEqual(try XCTUnwrap(whole.securityScore), score.value, accuracy: 0.001)
    }

    func testTheScoringTabMeasuresThroughTheSameRead() {
        let posture = SecurityPostureService.load(profile: profile, scope: Self.on)
        let candidates = SecurityScoreFactor.nativeDefaults
        let measured = SecurityPostureService.measures(
            for: candidates, snapshot: posture, scope: Self.on, dataDir: dataDir,
            config: try? ConfigLoader.loadFromString(Self.configText), computerDates: nil)
        for factor in candidates {
            XCTAssertEqual(
                measured[factor.key], posture.scoreMeasures[factor.key], "\(factor.key)")
        }
    }

    // MARK: - Overview

    func testRecentActivityListsTheKeptMacsOnly() async throws {
        let unmanagedSerials = Set((1...4).map { String(format: "FXTR02%02dFS", $0) })
        let on = try await OverviewLiveDataLoader.load(
            profile: profile, sections: [.recentActivity], scope: Self.on)
        XCTAssertEqual(on.recentDevices.count, OverviewLiveDataLoader.recentLimit)
        XCTAssertTrue(Set(on.recentDevices.map(\.serial)).isDisjoint(with: unmanagedSerials))
        let off = try await OverviewLiveDataLoader.load(
            profile: profile, sections: [.recentActivity])
        let wholeFleet = try await OverviewLiveDataLoader.load(
            profile: profile, sections: [.recentActivity], scope: .whole)
        XCTAssertEqual(off.recentDevices.map(\.id), wholeFleet.recentDevices.map(\.id))
        XCTAssertFalse(
            Set(off.recentDevices.map(\.serial)).isDisjoint(with: unmanagedSerials),
            "the whole fleet's list holds them, so the scope is what removed them")
    }

    func testAgentSharesDivideByEveryMacTheScopeSawNotJustTheKeptOnes() throws {
        let kept = try summary(exclude: true)
        XCTAssertEqual(OverviewLiveDataLoader.wholeFleetMacs(of: kept), 30)
        XCTAssertEqual(kept.totalDevices, 26)
        XCTAssertEqual(OverviewLiveDataLoader.wholeFleetMacs(of: try summary(exclude: false)), 30)
        XCTAssertEqual(OverviewLiveDataLoader.wholeFleetMacs(of: nil), 0)
    }

    /// A day whose total was already managed-only: the whole fleet is the day's total plus the
    /// overview's own unmanaged count, not the rows this login reads (`FleetScope.keptMacTotal`),
    /// so the agent cards divide by what the summary's EDR figure divides by.
    func testAgentSharesOfAManagedOnlyDayDivideByTheOverviewsWholeFleet() throws {
        func day(base: String?) -> DailySummary {
            DailySummary(
                date: "2026-12-01", totalDevices: 26, fileVaultPct: nil, compliancePct: nil,
                staleCount: nil, osCurrentPct: nil, crowdstrikePct: nil, patchPct: nil,
                fleetScope: RecordedFleetScope(
                    macsKey: RecordedFleetScope.unmanagedOut, macsBase: base, macsLeftOut: 3))
        }
        let managedOnly = day(base: "security" + DailySummary.managedOnlyBaseSuffix)
        XCTAssertEqual(
            OverviewLiveDataLoader.wholeFleetMacs(of: managedOnly, overviewUnmanaged: 7), 33)
        XCTAssertEqual(
            OverviewLiveDataLoader.wholeFleetMacs(of: managedOnly), 29,
            "no readable overview: the rows this login reads, the least the fleet holds")
        XCTAssertEqual(
            OverviewLiveDataLoader.wholeFleetMacs(of: day(base: "security"), overviewUnmanaged: 7),
            29, "an aggregate that counted every Mac is the kept total plus the rows left out")
    }

    func testTheOverviewReadsItsUnmanagedMacCountOnlyWithTheSwitchOn() async throws {
        // The fixture's own `overview` snapshot: the figure the summary writer reads.
        let expected = try XCTUnwrap(SiteScope.fleetTotal(
            SummaryScopeRun.overviewRows(dataDir: dataDir), resource: "Unmanaged Computers"))
        let on = try await OverviewLiveDataLoader.load(
            profile: profile, sections: [.securityAgents], scope: Self.on)
        XCTAssertEqual(on.overviewUnmanagedMacs, expected)
        let off = try await OverviewLiveDataLoader.load(
            profile: profile, sections: [.securityAgents], scope: .whole)
        XCTAssertNil(off.overviewUnmanagedMacs)
    }

    /// The Overview's Devices tile is the summary's kept totals; the Devices list counts through
    /// the same scope, so the two give one number.
    func testTheOverviewDevicesTileAndTheDevicesListAgreeWithTheSwitchOn() async throws {
        let kept = try summary(exclude: true)
        var products = EnvironmentProducts.demo
        products.products = [.jamfPro]
        let store = FleetDeviceStore()
        await store.load(
            workspace: profile,
            rules: DeviceRules(
                staleRule: StaleRule(days: 30), contactGapDays: 7, securityPolicy: .default,
                certWarningDays: 30, diskLevels: .defaults, excludeUnmanaged: true),
            demoMode: false, products: products)
        let listed = store.devices.filter(store.fleetScope.keeps)
        XCTAssertEqual(listed.count, kept.totalDevices + (kept.mobileDeviceCount ?? 0))
        XCTAssertEqual(
            ScoreCardFigures.devicesCaption(
                computers: kept.totalDevices, mobile: kept.mobileDeviceCount),
            "26 computers · 8 mobile")
    }

    // MARK: - Mobile findings

    func testMobileFindingsRunOverTheKeptDevicesAndCountNotManagedOverTheLeftOutOnes() throws {
        let unscoped = mobileDevicesFindings(profile: profile, staleDays: 30, now: Self.day).findings
        let offAudit = mobileDevicesFindings(
            profile: profile, staleDays: 30, now: Self.day, scope: .whole)
        XCTAssertNil(offAudit.scopeNote)
        let off = offAudit.findings
        XCTAssertEqual(off.map(\.name), unscoped.map(\.name))
        XCTAssertEqual(off.map(\.affected), unscoped.map(\.affected))
        let notManaged = try XCTUnwrap(off.first { $0.mobileFilter == MobileFinding.unmanaged.rawValue })
        XCTAssertEqual(notManaged.affected, 2)

        let onAudit = mobileDevicesFindings(
            profile: profile, staleDays: 30, now: Self.day, scope: Self.on)
        let on = onAudit.findings
        // The Audit lists what is wrong with the fleet, the left-out devices included: the kept
        // devices hold no unmanaged one, so this finding counts the ones the scope left out.
        let leftOut = try XCTUnwrap(on.first { $0.mobileFilter == MobileFinding.unmanaged.rawValue })
        XCTAssertEqual(leftOut.affected, 2)
        XCTAssertNil(leftOut.change, "the earlier day counted kept devices, so it holds no figure to compare")
        XCTAssertEqual(
            onAudit.scopeNote?.sentences,
            ["2 unmanaged mobile devices are left out of these figures.",
             "Figures that count every device, unmanaged ones included: Not managed."])
        var unreadable = FleetScope.whole
        unreadable.unreadable = true
        XCTAssertEqual(
            mobileDevicesFindings(
                profile: profile, staleDays: 30, now: Self.day, scope: unreadable)
                .scopeNote?.sentences,
            ["Unmanaged mobile devices could not be counted this run."])
        let snapshot = MobileFleetService.load(profile: profile).scoped(by: Self.on)
        XCTAssertEqual(snapshot.snapshot.totalDevices, 8)
        XCTAssertEqual(snapshot.leftOut, 2)
    }

    func testTheChangeIsReadAgainstADayCountedOverTheSameDevices() throws {
        let whole = try summary(exclude: false)
        let kept = try summary(exclude: true)
        XCTAssertNotNil(whole.mobile)
        let both = [whole, kept]
        XCTAssertEqual(
            MobileFinding.previous(in: both, before: "2026-12-18")?.date, whole.date)
        XCTAssertEqual(
            MobileFinding.previous(
                in: both, before: "2026-12-18", basis: RecordedFleetScope.unmanagedOut)?.date,
            kept.date)
        XCTAssertNil(MobileFinding.previous(in: [whole], before: "2026-12-18", basis: "uncounted"))
    }

    func testNoKeptDeviceLeavesNoDeviceNotTheListRows() throws {
        let source = TestFixtures.dir("fleet-scope/mobile-devices-list/mobile-devices-list.json")
        var rows = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(contentsOf: source)) as? [[String: Any]])
        for index in rows.indices {
            var general = rows[index]["general"] as? [String: Any] ?? [:]
            general["managed"] = false
            rows[index]["general"] = general
        }
        let allUnmanaged = dataDir.deletingLastPathComponent().appendingPathComponent("all-out")
        let kind = allUnmanaged.appendingPathComponent("mobile-devices-list", isDirectory: true)
        try FileManager.default.createDirectory(at: kind, withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: rows).write(
            to: kind.appendingPathComponent("mobile-devices-list_20261217-110000.json"))
        let loaded = MobileFleetService.load(dataDir: allUnmanaged)
        XCTAssertEqual(loaded.totalDevices, 10)
        let scoped = loaded.scoped(by: Self.on)
        XCTAssertEqual(scoped.snapshot.totalDevices, 0)
        XCTAssertEqual(scoped.leftOut, 10)
    }
}
