import XCTest
@testable import JamfReports

/// A `security` folder the app refuses (a refused data folder, a linked kind folder, a newest
/// entry that is a link) is a read that did not happen. The Security Posture and Compliance
/// Posture loaders and the Scoring card say so; "no security snapshot yet" is for a folder with
/// nothing in it (review checklist class 16).
@MainActor
final class UnreadableSecurityFolderTests: XCTestCase {
    private let profile = "unreadablesecprof"

    private struct Fixture {
        let workspace: URL
        let dataDir: URL
        var securityDir: URL { dataDir.appendingPathComponent("security", isDirectory: true) }
        let snapshot: URL
    }

    private func fixture(dataDir: String = "jamf-cli-data") throws -> Fixture {
        let root = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("JRC-UnreadableSec-\(UUID().uuidString)", isDirectory: true)
        let workspaces = root.appendingPathComponent("Jamf-Reports", isDirectory: true)
        let workspace = workspaces.appendingPathComponent(profile, isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", workspaces.path, 1)
        addTeardownBlock {
            unsetenv("JRC_TEST_WORKSPACES_ROOT")
            try? FileManager.default.removeItem(at: root)
        }
        try "jamf_cli:\n  data_dir: \"\(dataDir)\"\n".write(
            to: workspace.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
        let data = workspace.appendingPathComponent("jamf-cli-data", isDirectory: true)
        let snapshot = try GoldenFleetWorkspace.writeSnapshot(
            kind: "security", dataDir: data, at: Date().addingTimeInterval(-3600),
            rows: GoldenFleetWorkspace.securitySummaryPayload(
                total: 10, filevault: 9, sip: 10, firewall: 8, gatekeeper: 10))
        return Fixture(workspace: workspace, dataDir: data, snapshot: snapshot)
    }

    private func assertBothLoadersFail(_ what: String, file: StaticString = #filePath,
                                       line: UInt = #line) {
        XCTAssertNotNil(SecurityPostureService.load(profile: profile).loadError,
                        "Security Posture: \(what)", file: file, line: line)
        XCTAssertNotNil(CompliancePostureService.load(profile: profile).loadError,
                        "Compliance Posture: \(what)", file: file, line: line)
    }

    func testAFolderThatReadsIsNotAFailure() throws {
        _ = try fixture()
        let security = SecurityPostureService.load(profile: profile)
        XCTAssertNil(security.loadError)
        XCTAssertEqual(security.totalDevices, 10)
        XCTAssertNil(CompliancePostureService.load(profile: profile).loadError)
    }

    func testNothingCollectedIsStillNoSnapshotYet() throws {
        let made = try fixture()
        try FileManager.default.removeItem(at: made.securityDir)
        XCTAssertEqual(SecurityPostureService.load(profile: profile), .empty)
        XCTAssertEqual(CompliancePostureService.load(profile: profile), .empty)
        XCTAssertNil(SecurityPostureService.load(profile: "noworkspaceunreadable").loadError)
    }

    func testARefusedDataFolderIsAFailureNotNothingCollected() throws {
        _ = try fixture(dataDir: "/etc")
        assertBothLoadersFail("a data_dir the path rules refuse")
    }

    func testALinkedSecurityFolderIsAFailureNotNothingCollected() throws {
        let made = try fixture()
        let real = made.dataDir.appendingPathComponent("elsewhere", isDirectory: true)
        try FileManager.default.moveItem(at: made.securityDir, to: real)
        try FileManager.default.createSymbolicLink(at: made.securityDir, withDestinationURL: real)
        assertBothLoadersFail("a security folder that is a link")
    }

    func testANewestEntryThatIsALinkIsAFailureNotAnOlderDay() throws {
        let made = try fixture()
        let newer = made.securityDir.appendingPathComponent(
            "security_\(GoldenFleetClock.stamp(Date())).json")
        // A link that leaves the folder is dropped by the pickers, so the older day read as the
        // newest one.
        let outside = made.dataDir.appendingPathComponent("outside.json")
        try FileManager.default.copyItem(at: made.snapshot, to: outside)
        try FileManager.default.createSymbolicLink(at: newer, withDestinationURL: outside)
        assertBothLoadersFail("a newest entry that is a link out of the folder")
    }

    /// The Scoring card read the posture snapshot and never its `loadError`, so a folder the
    /// screen could not read showed "No data yet" beside the factors.
    func testTheScoringCardSaysTheSecuritySnapshotCouldNotBeReadForAnUnreadableFolder() throws {
        let made = try fixture()
        XCTAssertNil(ScoreFactorsSnapshot.load(profile: profile).unread)
        let real = made.dataDir.appendingPathComponent("elsewhere", isDirectory: true)
        try FileManager.default.moveItem(at: made.securityDir, to: real)
        try FileManager.default.createSymbolicLink(at: made.securityDir, withDestinationURL: real)
        XCTAssertEqual(ScoreFactorsSnapshot.load(profile: profile).unread, .security)
    }

    func testTheScoringCardSaysTheSecuritySnapshotCouldNotBeReadForACorruptOne() throws {
        let made = try fixture()
        try Data("{ not json".utf8).write(to: made.snapshot)
        XCTAssertEqual(ScoreFactorsSnapshot.load(profile: profile).unread, .security)
    }

    /// A data folder the app refuses reads no source at all, so every share is unknown: the card
    /// keeps the whole-card state for it.
    func testTheScoringCardSaysTheDataCouldNotBeReadForARefusedDataFolder() throws {
        _ = try fixture(dataDir: "/etc")
        XCTAssertEqual(ScoreFactorsSnapshot.load(profile: profile).unread, .data)
    }

    /// One unread source must not blank the results that came from others (CodeRabbit, layer 33):
    /// beside a damaged `security` file the patch share stands, the four security rows say they
    /// could not be read, and a factor with no snapshot says "No data yet", not "Could not be
    /// read". The scope footnote and the check-in rule still show, since those shares were counted.
    func testADamagedSecurityFileLeavesTheOtherSharesStanding() throws {
        let made = try fixture()
        try GoldenFleetWorkspace.writePatchStatus(
            dataDir: made.dataDir, at: Date().addingTimeInterval(-3600),
            rows: [GoldenFleetWorkspace.patchRow(id: "1", title: "App", onLatest: 8, total: 10)])
        try Data("{ not json".utf8).write(to: made.snapshot)
        let loaded = ScoreFactorsSnapshot.load(profile: profile)
        XCTAssertEqual(loaded.unread, .security)
        let policy = SecurityControlPolicy.default
        func status(_ factor: SecurityScoreFactor) -> String {
            ScoreFactorsCard.status(
                of: factor, snapshot: loaded, policy: policy, format: .standard)
        }
        XCTAssertEqual(status(.init(.patchCompliance, weight: 5)), "80.0% of Macs pass")
        for kind in [SecurityScoreFactor.Kind.fileVault, .sip, .firewall, .gatekeeper] {
            XCTAssertEqual(status(.init(kind, weight: 5)), "Could not be read", "\(kind)")
        }
        XCTAssertEqual(status(.init(.secureBoot, weight: 5)), "No data yet",
                       "no computers snapshot was collected: that is not an unread one")
        XCTAssertTrue(loaded.staleRuleApplied)
        XCTAssertEqual(
            ScoreFactorsCard.label(of: .init(.checkedIn, weight: 5), snapshot: {
                var read = loaded; read.staleDays = 45; return read
            }()), "Checked in within 45 days")
        XCTAssertEqual(
            ScoreFactorsCard.unreadSentence(.security),
            "The security snapshot could not be read, so the shares that need it (FileVault, SIP, "
            + "Firewall, Gatekeeper and each security agent) are not shown.")
    }

    /// A Falcon agent factor beside a sip one, and 4 Macs of which 3 report Falcon connected.
    private func writeFalconRows(_ made: Fixture) throws {
        try """
            security_agents:
              - name: Falcon
                column: Falcon State
                connected_value: connected
            security_policy:
              score_factors:
                - {factor: sip, weight: 10}
                - {factor: agent, agent: Falcon, weight: 5}
            """.write(
            to: made.workspace.appendingPathComponent("config.yaml"), atomically: true,
            encoding: .utf8)
        var rows: [[String: Any]] = []
        for index in 0..<4 {
            rows.append(GoldenFleetWorkspace.eaRow(
                device: "mac-\(index)", ea: "Falcon State", value: index < 3 ? "connected" : "off"))
        }
        _ = try GoldenFleetWorkspace.writeEAResults(
            dataDir: made.dataDir, at: Date().addingTimeInterval(-3600), rows: rows)
    }

    /// The agent share divides by the security snapshot's Mac count: with the snapshot unread the
    /// same measure would divide by the Macs that report the agent (3 of 4, not 3 of 10) and read
    /// higher than the fleet it counts. The row says it could not be read instead of showing it.
    func testADamagedSecurityFileDropsTheAgentShareThatNeedsItsMacCount() throws {
        let made = try fixture()
        try writeFalconRows(made)
        let agent = SecurityScoreFactor(.agent, weight: 5, target: "Falcon")

        let intact = ScoreFactorsSnapshot.load(profile: profile)
        XCTAssertEqual(intact.measures["agent:falcon"],
                       SecurityScoreMeasure(passing: 3, evaluated: 10))
        XCTAssertFalse(intact.isUnread(agent))

        try Data("{ not json".utf8).write(to: made.snapshot)
        let damaged = ScoreFactorsSnapshot.load(profile: profile)
        XCTAssertEqual(damaged.unread, .security)
        XCTAssertNil(damaged.measures["agent:falcon"],
                     "3 of the 4 Macs that report is not the fleet's share")
        XCTAssertTrue(damaged.isUnread(agent))
        XCTAssertEqual(
            ScoreFactorsCard.status(
                of: agent, snapshot: damaged, policy: .default, format: .standard),
            "Could not be read")
    }

    /// No security snapshot at all is "no data yet" for the controls, and the agent share would
    /// divide by the 4 Macs that report Falcon, so it reads 75% of a fleet nobody counted.
    func testNoSecuritySnapshotLeavesTheAgentShareWithNoDataYet() throws {
        let made = try fixture()
        try writeFalconRows(made)
        try FileManager.default.removeItem(at: made.securityDir)
        let loaded = ScoreFactorsSnapshot.load(profile: profile)
        XCTAssertNil(loaded.unread, "an empty folder is not an unread one")
        XCTAssertNil(loaded.measures["agent:falcon"])
        XCTAssertEqual(
            ScoreFactorsCard.status(
                of: .init(.agent, weight: 5, target: "Falcon"), snapshot: loaded,
                policy: .default, format: .standard),
            "No data yet")
    }

    /// With the security snapshot unread, the controls and the agent are dropped, so the factors
    /// that did read would score over a smaller whole than the saved list's: no part is shown.
    func testNoPartOfTheScoreIsShownBesideAFactorThatDidNotRead() throws {
        let sip = SecurityScoreFactor(.sip, weight: 10)
        let patch = SecurityScoreFactor(.patchCompliance, weight: 5)
        let checkedIn = SecurityScoreFactor(.checkedIn, weight: 5)
        let measure = SecurityScoreMeasure(passing: 4, evaluated: 5)
        var snapshot = ScoreFactorsSnapshot(
            measures: [patch.key: measure, checkedIn.key: measure])
        var policy = SecurityControlPolicy.default
        policy.scoreFactors = [sip, patch, checkedIn]
        let all = [sip, patch, checkedIn]
        XCTAssertEqual(
            ScoreFactorsCard.scoringWeight(all, snapshot: snapshot, policy: policy),
            [patch.key: 5, checkedIn.key: 5], "nothing unread: the two that have data score")
        snapshot.unread = .security
        XCTAssertEqual(
            ScoreFactorsCard.scoringWeight(all, snapshot: snapshot, policy: policy), [:])
        policy.scoreFactors = [patch, checkedIn]
        XCTAssertEqual(
            ScoreFactorsCard.scoringWeight([patch, checkedIn], snapshot: snapshot, policy: policy),
            [patch.key: 5, checkedIn.key: 5],
            "the list holds no factor that reads the security snapshot")
    }

    /// The other sources' shares are counted over every Mac when the security rows that recount
    /// them could not be read, so with the scope on the footnote says the scope was not applied;
    /// before, the unread flag hid it.
    func testTheScopeFootnoteStaysBesideTheSharesAFailedSecurityReadLeaves() throws {
        let made = try fixture()
        try "devices:\n  exclude_unmanaged: true\n".write(
            to: made.workspace.appendingPathComponent("config.yaml"), atomically: true,
            encoding: .utf8)
        try Data("{ not json".utf8).write(to: made.snapshot)
        let loaded = ScoreFactorsSnapshot.load(profile: profile)
        XCTAssertEqual(loaded.unread, .security)
        XCTAssertEqual(
            loaded.scopeNote?.sentences, ["Unmanaged Macs could not be counted this run."])
        XCTAssertTrue(loaded.staleRuleApplied)
        XCTAssertFalse(ScoreFactorsSnapshot(unread: .data).staleRuleApplied)
        XCTAssertFalse(ScoreFactorsSnapshot(unread: .config).staleRuleApplied)
        XCTAssertTrue(ScoreFactorsSnapshot().staleRuleApplied)
        // The card's own line replaces the footnote's "this run" wording.
        XCTAssertEqual(
            ScoreFactorsCard.wholeFleetSharesSentence(loaded),
            "Leave unmanaged devices out is on, but the other shares count every Mac, unmanaged "
            + "ones included, because the security snapshot that applies it could not be read.")
        XCTAssertNil(ScoreFactorsCard.wholeFleetSharesSentence(ScoreFactorsSnapshot()))
    }

    // MARK: Folder shapes

    /// A plain file where the folder should be listed as empty, so it read as nothing collected.
    func testAPlainFileNamedSecurityIsAFailureNotNothingCollected() throws {
        let made = try fixture()
        try FileManager.default.removeItem(at: made.securityDir)
        try Data("not a folder".utf8).write(to: made.securityDir)
        XCTAssertTrue(FileManager.isUnreadableSnapshotFolder(made.securityDir))
        assertBothLoadersFail("a plain file where the security folder should be")
        XCTAssertEqual(ScoreFactorsSnapshot.load(profile: profile).unread, .security)
    }

    /// A peer can replace the data folder itself with a plain file: the kind folder below it is
    /// then not missing, it cannot exist.
    func testAPlainFileWhereTheDataFolderShouldBeIsAFailureNotNothingCollected() throws {
        let made = try fixture()
        try FileManager.default.removeItem(at: made.dataDir)
        try Data("not a folder".utf8).write(to: made.dataDir)
        XCTAssertTrue(FileManager.isUnreadableSnapshotFolder(made.securityDir))
        assertBothLoadersFail("a plain file where the data folder should be")
    }

    func testASecurityFolderThatCannotBeListedIsAFailureNotNothingCollected() throws {
        let made = try fixture()
        XCTAssertEqual(chmod(made.securityDir.path, 0o000), 0)
        addTeardownBlock { _ = chmod(made.securityDir.path, 0o755) }
        try XCTSkipIf(
            (try? FileManager.default.contentsOfDirectory(atPath: made.securityDir.path)) != nil,
            "this account can list a folder with no permissions")
        XCTAssertTrue(FileManager.isUnreadableSnapshotFolder(made.securityDir))
        assertBothLoadersFail("a security folder that cannot be listed")
    }

    func testMissingAndEmptyFoldersAreNotUnreadable() throws {
        let made = try fixture()
        let missing = made.dataDir.appendingPathComponent("never-collected", isDirectory: true)
        XCTAssertFalse(FileManager.isUnreadableSnapshotFolder(missing))
        let empty = made.dataDir.appendingPathComponent("empty-kind", isDirectory: true)
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        XCTAssertFalse(FileManager.isUnreadableSnapshotFolder(empty))
        XCTAssertFalse(FileManager.isUnreadableSnapshotFolder(made.securityDir))
    }

    /// The error card says the read failed; a chip saying the kind was never collected beside it
    /// would contradict it.
    func testTheFreshnessChipExpectsNothingWhenTheReadFailed() {
        XCTAssertEqual(
            SecurityPostureView.expectedFreshnessKinds(.failed(.unreadable)), [])
        XCTAssertEqual(SecurityPostureView.expectedFreshnessKinds(.empty), ["security"])
    }

    /// A failed `security` read stops the claims that need it, not the mSCP baselines, which come
    /// from `ea-results` and the config's baselines (CodeRabbit, layer 33): the screen keeps the
    /// baseline cards under a banner, and shows the error card alone only when none evaluated.
    func testAFailedSecurityReadKeepsTheBaselineCardsThatEvaluated() {
        let failed = CompliancePostureService.Snapshot.failed(.damaged("security_2026-12-20.json"))
        let baselines = DemoData.complianceBaselineResults
        XCTAssertFalse(baselines.isEmpty, "set up: the demo evaluated a baseline")
        typealias Screen = CompliancePostureView
        XCTAssertEqual(Screen.shown(snapshot: failed, baselines: baselines), .baselinesOnly)
        XCTAssertEqual(Screen.shown(snapshot: failed, baselines: []), .failure)
        XCTAssertEqual(Screen.shown(snapshot: .empty, baselines: []), .empty)
        XCTAssertEqual(Screen.shown(snapshot: .empty, baselines: baselines), .figures)
        XCTAssertEqual(
            Screen.shown(snapshot: DemoData.compliancePostureSnapshot, baselines: []), .figures)
    }

    /// The same, end to end: a damaged `security` file beside a readable `ea-results` file and a
    /// configured baseline loads a failed snapshot and evaluated baselines.
    func testADamagedSecurityFileBesideReadableBaselinesLoadsBothHalves() throws {
        let made = try fixture()
        try """
            compliance:
              enabled: true
              baselines:
                - name: Baseline A
                  failures_count_column: Count A
            """.write(
            to: made.workspace.appendingPathComponent("config.yaml"), atomically: true,
            encoding: .utf8)
        let rows = (0..<4).map {
            GoldenFleetWorkspace.eaRow(device: "mac-\($0)", ea: "Count A", value: $0)
        }
        _ = try GoldenFleetWorkspace.writeEAResults(
            dataDir: made.dataDir, at: Date().addingTimeInterval(-3600), rows: rows)
        try Data("{ not json".utf8).write(to: made.snapshot)

        let snapshot = CompliancePostureService.load(profile: profile)
        let outcome = CompliancePostureView.loadBaselineOutcome(profile: profile)
        XCTAssertNotNil(snapshot.loadError, "the security file is damaged")
        XCTAssertEqual(outcome.results.map(\.name), ["Baseline A"])
        XCTAssertEqual(outcome.results.first?.devicesWithData, 4)
        XCTAssertEqual(
            CompliancePostureView.shown(snapshot: snapshot, baselines: outcome.results),
            .baselinesOnly)
    }

    func testNoNeverCollectedBannerOrProxyNoteBesideAFailedRead() {
        let failedSecurity = SecurityPostureService.Snapshot.failed(.unreadable)
        XCTAssertFalse(SecurityPostureView.showsCollectNowBanner(failedSecurity))
        XCTAssertTrue(SecurityPostureView.showsCollectNowBanner(.empty))
        let failed = CompliancePostureService.Snapshot.failed(.unreadable)
        XCTAssertFalse(CompliancePostureView.showsCollectNowBanner(failed))
        XCTAssertFalse(CompliancePostureView.showsProxyNote(
            snapshot: failed, baselinesEmpty: true, baselinesUnread: false))
        XCTAssertTrue(CompliancePostureView.showsProxyNote(
            snapshot: .empty, baselinesEmpty: true, baselinesUnread: false))
        XCTAssertFalse(CompliancePostureView.showsProxyNote(
            snapshot: .empty, baselinesEmpty: false, baselinesUnread: false))
        // Baselines the config names or the results file holds, but that could not be read, are
        // not "no baselines": the card would tell a reader to configure what is already set up.
        XCTAssertFalse(CompliancePostureView.showsProxyNote(
            snapshot: .empty, baselinesEmpty: true, baselinesUnread: true))
    }

    func testTheScoringHeaderMakesNoClaimAboutAListItCouldNotRead() {
        XCTAssertFalse(ScoreFactorsCard.listIsKnown(ScoreFactorsSnapshot(unread: .config)))
        XCTAssertTrue(ScoreFactorsCard.listIsKnown(ScoreFactorsSnapshot(unread: .data)))
        XCTAssertTrue(ScoreFactorsCard.listIsKnown(ScoreFactorsSnapshot(unread: .security)))
        XCTAssertTrue(ScoreFactorsCard.listIsKnown(ScoreFactorsSnapshot()))
    }
}
