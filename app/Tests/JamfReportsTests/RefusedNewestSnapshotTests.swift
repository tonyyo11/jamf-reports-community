import XCTest
@testable import JamfReports

/// A newest snapshot a read refused is "not read", never "no snapshot found" and never an empty
/// answer: the refusal is recorded under the kind the loader asked for, by every reader of the
/// picked file, and the error that ends a run keeps what it found at the moment it was thrown.
final class RefusedNewestSnapshotTests: XCTestCase {

    private var root: URL!
    private var data: URL { root.appendingPathComponent("data", isDirectory: true) }

    private final class Lines: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [String] = []
        func add(_ line: CLIBridge.LogLine) { lock.withLock { stored.append(line.text) } }
        var all: [String] { lock.withLock { stored } }
    }

    override func setUpWithError() throws {
        try super.setUpWithError()
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-refused-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        BoundedFile.resetSizeRefusals()
    }

    override func tearDownWithError() throws {
        BoundedFile.resetSizeRefusals()
        try? FileManager.default.removeItem(at: root)
        try super.tearDownWithError()
    }

    /// A newest file that is a folder, which `read` refuses as "not a regular file".
    private func refusedFolder(_ kind: String, stamp: String = "20261219T080000") throws {
        let url = data.appendingPathComponent("\(kind)/\(kind)_\(stamp).json")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    private func report(_ yaml: String = "") throws -> HtmlReport {
        HtmlReport(config: try ConfigLoader.loadFromString(yaml), dataDir: data)
    }

    /// A file over the inventory limit that takes no disk: the read refuses it by size.
    private func sparse(_ url: URL) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        XCTAssertTrue(FileManager.default.createFile(atPath: url.path, contents: nil))
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: UInt64(BoundedFile.inventoryLimit + 1))
        try handle.close()
    }

    // MARK: - The kind a refused file is recorded under

    /// Any `*.json` in a kind folder can be the newest, and a flat name can carry any text after
    /// its kind: the loader asked for a spelling of its own kind, so that is the kind named, not a
    /// stem a peer chose. Before, `zz` was the kind, no loader asked for it, and the tab said "no
    /// snapshot found" about a file it had refused.
    func testASizeRefusalIsRecordedUnderTheLoadersSpellingWhateverTheStem() throws {
        let names = CoreDashboard.computersKinds
        let cases = [
            ("computers/zz_20261221T120000.json", "computers"),
            ("computers-list/zz_20261221T120000.json", "computers-list"),
            ("computers_zz_20261221T120000.json", "computers"),
        ]
        for (path, kind) in cases {
            BoundedFile.resetSizeRefusals()
            let file = data.appendingPathComponent(path)
            try sparse(file)
            XCTAssertNil(BoundedFile.readNewestSnapshotLogged(file, kind: names, inside: data))
            XCTAssertEqual(BoundedFile.allSizeRefusals.map(\.kind), [kind], path)
            XCTAssertNotNil(BoundedFile.sizeRefusal(forAnyOf: names), path)
        }
        XCTAssertTrue(
            try XCTUnwrap(CoreDashboardError.noCachedData(names: names).skipReason)
                .hasPrefix("the computers snapshot is "))
    }

    /// The engine's own loader (the summary, the score inputs, the Overview) says a refused
    /// newest file the way the tab loaders do: it throws and records the refusal under the kind it
    /// was asked for, in the folder, under another spelling, or flat in the data folder.
    func testTheEngineLoaderRecordsARefusedNewestFileUnderItsKind() throws {
        let cases = [
            ("computers/computers_20261221T120000.json", "computers"),
            ("computers-list/computers-list_20261221T120000.json", "computers-list"),
            ("computers_zz_20261221T120000.json", "computers"),
        ]
        for (path, kind) in cases {
            BoundedFile.resetSizeRefusals()
            let file = data.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file, withIntermediateDirectories: true)
            XCTAssertThrowsError(
                try ReportEngine.loadLatestSnapshotData(kind: "computers", dataDir: data), path)
            XCTAssertEqual(BoundedFile.allOtherRefusals.map(\.kind), [kind], path)
            try FileManager.default.removeItem(at: file)
        }
        BoundedFile.resetSizeRefusals()
        let big = data.appendingPathComponent("computers/computers_20261221T130000.json")
        try sparse(big)
        XCTAssertThrowsError(try ReportEngine.loadLatestSnapshotData(kind: "computers", dataDir: data))
        XCTAssertEqual(BoundedFile.allSizeRefusals.map(\.kind), ["computers"])
    }

    /// A refusal other than size goes under the spelling the loader passed, by folder or name.
    func testAnotherRefusalIsRecordedUnderTheLoadersSpellingWhateverTheStem() throws {
        let names = CoreDashboard.computersKinds
        for (path, kind) in [("computers-list/zz_20261221T120000.json", "computers-list"),
                             ("computers_zz_20261221T120000.json", "computers")] {
            BoundedFile.resetSizeRefusals()
            let file = data.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file, withIntermediateDirectories: true)
            XCTAssertNil(BoundedFile.readNewestSnapshotLogged(file, kind: names, inside: data))
            XCTAssertEqual(BoundedFile.allOtherRefusals.map(\.kind), [kind], path)
        }
    }

    /// The same file, found by the engine's own entry: the sparse file is over the inventory
    /// limit, so the run log names the computers snapshot, not a stem a peer chose.
    func testTheHTMLEntryNamesTheFoldersKindForAFileOfAnotherStem() async throws {
        try sparse(data.appendingPathComponent("computers/zz_20261219T080000.json"))
        let lines = Lines()
        try await ReportEngine.generateHTML(
            config: ReportConfig(), dataDir: data,
            outputURL: root.appendingPathComponent("refused.html"),
            workspace: try WorkspaceID(validating: "refused"), locateJamfCLI: { nil },
            onLine: lines.add)
        XCTAssertTrue(
            lines.all.contains { $0.hasPrefix("[warn] the computers snapshot is ") },
            "\(lines.all)")
        XCTAssertFalse(lines.all.contains { $0.contains("the zz snapshot") }, "\(lines.all)")
    }

    // MARK: - Every reader of the picked file records the refusal

    /// `rows` read the newest file with a reader that records nothing, so a folder, a link or an
    /// unreadable file in the newest place left the section empty with no word in the log.
    func testTheHTMLRowsRecordARefusedNewestSnapshotUnderTheKindAsked() throws {
        try refusedFolder("security")
        try refusedFolder("audit-findings")
        let inputs = try report().loadInputs(for: Set(SectionID.allCases))
        XCTAssertTrue(inputs.security.isEmpty)
        XCTAssertEqual(
            BoundedFile.allOtherRefusals.map(\.kind), ["audit-findings", "security"])
    }

    /// A newest link is refused too, under the spelling it carries.
    func testALinkedNewestAuditSnapshotIsRecordedUnderItsOwnSpelling() throws {
        let fm = FileManager.default
        let folder = data.appendingPathComponent("audit", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let target = root.appendingPathComponent("elsewhere.json")
        try Data("[]".utf8).write(to: target)
        try fm.createSymbolicLink(
            at: folder.appendingPathComponent("audit_20261219T080000.json"),
            withDestinationURL: target)
        _ = try report().loadInputs(for: Set(SectionID.allCases))
        XCTAssertEqual(BoundedFile.allOtherRefusals.map(\.kind), ["audit"])
    }

    /// The failure scans read the newest file of each spelling one by one.
    func testAFailureScanRecordsARefusedNewestSnapshot() throws {
        try refusedFolder("patch-device-failures")
        let inputs = try report().loadInputs(for: Set(SectionID.allCases))
        XCTAssertEqual(inputs.unreadableFailureScans, ["patch"])
        XCTAssertEqual(BoundedFile.allOtherRefusals.map(\.kind), ["patch-device-failures"])
    }

    /// The HTML report's own loader of one kind, which the security counts and the Protect
    /// readers go through.
    func testTheHTMLKindLoaderRecordsARefusedNewestSnapshot() throws {
        try refusedFolder("security")
        XCTAssertNil(try report().loadJSONData(kind: "security"))
        XCTAssertEqual(BoundedFile.allOtherRefusals.map(\.kind), ["security"])
    }

    /// The summary's scope reads the newest `computers` and `device-compliance` rows the way the
    /// workbook picks them, with the loaders' reader. (The HTML report's own scope reader runs
    /// only after `rows` read the same file, so its record cannot be told from `rows`'.)
    func testTheScopeKeysRecordARefusedNewestSnapshot() throws {
        let scope = FleetScope(excludesUnmanaged: true)
        try refusedFolder("computers")
        _ = SummaryScopeRun.keys(scope: scope, dataDir: data)
        XCTAssertEqual(BoundedFile.allOtherRefusals.map(\.kind), ["computers"])
        BoundedFile.resetSizeRefusals()
        try FileManager.default.removeItem(at: data.appendingPathComponent("computers"))
        try refusedFolder("device-compliance")
        _ = SummaryScopeRun.keys(scope: scope, dataDir: data)
        XCTAssertEqual(BoundedFile.allOtherRefusals.map(\.kind), ["device-compliance"])
    }

    /// With the switch off, the HTML report reads `device-compliance` for its own rows, and a
    /// refused newest file is recorded as the other readers' are.
    func testTheHTMLComplianceRowsRecordARefusedNewestSnapshot() throws {
        try refusedFolder("device-compliance")
        _ = try report().loadInputs(for: Set(SectionID.allCases))
        XCTAssertEqual(BoundedFile.allOtherRefusals.map(\.kind), ["device-compliance"])
    }

    /// The Platform audit snapshot, read when the workspace's Platform profile is its own.
    func testThePlatformAuditReadRecordsARefusedNewestSnapshot() throws {
        try refusedFolder(ReportEngine.platformAuditKind)
        var html = try report("profiles:\n  jamf_pro: refused\n  platform: refused-platform\n")
        html.workspace = WorkspaceID("refused")
        let inputs = html.loadInputs(for: Set(SectionID.allCases))
        XCTAssertTrue(inputs.platformAuditNotRead)
        XCTAssertEqual(BoundedFile.allOtherRefusals.map(\.kind), [ReportEngine.platformAuditKind])
    }

    /// The extension attribute results the agent-health section counts: said as not read, with
    /// the refusal's own words, not as "no extension attribute results in the snapshot".
    func testTheEAResultsReadRecordsARefusedNewestSnapshotAndTheSectionSaysWhy() throws {
        try refusedFolder("ea-results")
        let html = try report(agentYAML)
        let inputs = html.loadInputs(for: Set(SectionID.allCases))
        XCTAssertNil(inputs.eaRows)
        XCTAssertEqual(BoundedFile.allOtherRefusals.map(\.kind), ["ea-results"])
        XCTAssertEqual(
            html.buildAgentHealth(eaRows: nil, fleet: 0).omission,
            "the ea-results snapshot was not read: not a regular file")
    }

    /// A newest file that is cut off or is not a list is a read that did not happen, recorded
    /// under its kind as a refused one is: the agents section says it was not read, not that the
    /// snapshot held no extension attribute results, and the Protect readers say the same.
    func testADamagedNewestFileIsRecordedWhereTheHtmlReportReadsEaResultsAndProtect() throws {
        func damage(_ kind: String) throws {
            let file = data.appendingPathComponent("\(kind)/\(kind)_20261219T080000.json")
            try FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(#"{"cut off":"#.utf8).write(to: file)
        }
        try damage("ea-results")
        let html = try report(agentYAML)
        let inputs = html.loadInputs(for: Set(SectionID.allCases))
        XCTAssertNil(inputs.eaRows)
        XCTAssertEqual(BoundedFile.allOtherRefusals.map(\.kind), ["ea-results"])
        XCTAssertNotEqual(
            html.buildAgentHealth(eaRows: nil, fleet: 0).omission,
            "no extension attribute results in the snapshot")

        BoundedFile.resetSizeRefusals()
        try damage("device-compliance")
        _ = html.loadInputs(for: Set(SectionID.allCases))
        XCTAssertTrue(
            BoundedFile.allOtherRefusals.map(\.kind).contains("device-compliance"),
            "\(BoundedFile.allOtherRefusals)")

        BoundedFile.resetSizeRefusals()
        var config = ReportConfig().withDefaults()
        config.protect = ProtectConfig(enabled: true, profile: nil)
        try damage("protect-computers")
        guard case .unreadable = HtmlReport(config: config, dataDir: data).loadProtectAgents()
        else { return XCTFail("a damaged newest file is unreadable") }
        XCTAssertEqual(BoundedFile.allOtherRefusals.map(\.kind), ["protect-computers"])

        BoundedFile.resetSizeRefusals()
        try damage("protect-alerts")
        _ = HtmlReport(config: config, dataDir: data).buildProtectAlerts(protectDataDir: data)
        XCTAssertEqual(BoundedFile.allOtherRefusals.map(\.kind), ["protect-alerts"])
    }

    private let agentYAML = """
    security_agents:
      - name: "Falcon"
        column: "Falcon - Status"
        connected_value: "Running"
    """

    /// The Protect readers share the report's data folder.
    func testTheProtectReadersRecordARefusedNewestSnapshot() throws {
        var config = ReportConfig().withDefaults()
        config.protect = ProtectConfig(enabled: true, profile: nil)
        try refusedFolder("protect-computers")
        guard case .unreadable = HtmlReport(config: config, dataDir: data).loadProtectAgents()
        else { return XCTFail("a refused newest file is unreadable, not collected nothing") }
        XCTAssertEqual(BoundedFile.allOtherRefusals.map(\.kind), ["protect-computers"])
        BoundedFile.resetSizeRefusals()
        try refusedFolder("protect-alerts")
        _ = HtmlReport(config: config, dataDir: data).buildProtectAlerts(protectDataDir: data)
        XCTAssertEqual(BoundedFile.allOtherRefusals.map(\.kind), ["protect-alerts"])
    }

    /// A plain file where the Protect computers folder should be is a read that did not happen,
    /// not a Protect nobody collected.
    func testAnUnusableProtectComputersFolderIsUnreadableNotUncollected() throws {
        var config = ReportConfig().withDefaults()
        config.protect = ProtectConfig(enabled: true, profile: nil)
        try Data("not a folder".utf8).write(to: data.appendingPathComponent("protect-computers"))
        guard case .unreadable = HtmlReport(config: config, dataDir: data).loadProtectAgents()
        else { return XCTFail("an unusable kind folder is unreadable, not uncollected") }
    }

    /// The safety net over a computers inventory the report could not read says so: not judged
    /// against no Macs, and not "not collected" either.
    private func safetyNetNote(afterBreaking breakComputers: () throws -> Void) throws -> String? {
        let ade = ReportEngine.adeDevicesKind
        let list = data.appendingPathComponent("\(ade)/\(ade)_20261219T100000.json")
        try FileManager.default.createDirectory(
            at: list.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"instances":1,"rows":[]}"#.utf8).write(to: list)
        try SiteScopeRecord(scope: .notApplicable, collectedAt: Date(), profile: "p")
            .save(stateDir: data.appendingPathComponent("state", isDirectory: true))
        try breakComputers()
        // The list is dated 19 December: a default clock past its 168-hour limit judges the net
        // as a stale list before it looks at the inventory.
        var judged = try report()
        judged.now = try XCTUnwrap(Calendar.current.date(
            from: DateComponents(year: 2026, month: 12, day: 19, hour: 18)))
        return judged.loadInputs(for: [.needsAttention]).safetyNet?.sectionNote
    }

    func testTheSafetyNetSaysAnUnusableComputersFolderCouldNotBeRead() throws {
        let note = try safetyNetNote {
            try Data("not a folder".utf8).write(to: data.appendingPathComponent("computers"))
        }
        XCTAssertEqual(note, "Not judged: inventory could not be read")
    }

    func testTheSafetyNetSaysARefusedComputersFileCouldNotBeRead() throws {
        let note = try safetyNetNote {
            try sparse(data.appendingPathComponent("computers/computers_20261219T100000.json"))
        }
        XCTAssertEqual(note, "Not judged: inventory could not be read")
    }

    /// The report says in its appendix what it was refused, as it does for a file over the limit.
    func testTheReportAppendixNamesARefusedSnapshot() async throws {
        try refusedFolder("security")
        let out = root.appendingPathComponent("refused.html")
        try await ReportEngine.generateHTML(
            config: ReportConfig(), dataDir: data, outputURL: out,
            workspace: try WorkspaceID(validating: "refused"), locateJamfCLI: { nil },
            onLine: { _ in })
        let html = try String(contentsOf: out, encoding: .utf8)
        XCTAssertTrue(
            html.contains("security data — the security snapshot was not read: not a regular file"))
    }

    /// An audit snapshot the read refused is not an audit that found nothing.
    func testARefusedNewestAuditSnapshotIsNamedAsNotRead() throws {
        try refusedFolder("audit-findings")
        let inputs = try report().loadInputs(for: Set(SectionID.allCases))
        XCTAssertTrue(inputs.auditFindings.isEmpty)
        XCTAssertTrue(inputs.auditNotRead)
    }

    // MARK: - The audit's "not read" note follows the snapshot the rows came from

    /// `rows` takes the newest of `audit-findings` and `audit`; the note asked only `audit`, so an
    /// older `null` there flagged an audit as unread when a newer `audit-findings` had been read.
    func testANewerAuditFindingsSnapshotIsNotCalledUnreadByAnOlderNullAudit() throws {
        try save("audit", "null", stamp: "20261201T060000")
        try save("audit-findings", "[{\"name\":\"No FileVault\"}]", stamp: "20261202T060000")
        let inputs = try report().loadInputs(for: Set(SectionID.allCases))
        XCTAssertEqual(inputs.auditFindings.count, 1)
        XCTAssertFalse(inputs.auditNotRead)
    }

    /// A newer empty list under one spelling is the file the rows came from; an older `null`
    /// under the other is not read at all, so it cannot make the audit "not read". (The test
    /// above has a row, so it passes whichever spelling the note asks.)
    func testANewerEmptyAuditFindingsListIsNotCalledUnreadByAnOlderNullAudit() throws {
        try save("audit", "null", stamp: "20261201T060000")
        try save("audit-findings", "[]", stamp: "20261202T060000")
        let inputs = try report().loadInputs(for: Set(SectionID.allCases))
        XCTAssertTrue(inputs.auditFindings.isEmpty)
        XCTAssertFalse(inputs.auditNotRead)
    }

    /// The other way round: the newest of the two is the `null` one, so it was not read.
    func testANullAuditNewerThanAuditFindingsIsNamedAsNotRead() throws {
        try save("audit-findings", "[{\"name\":\"No FileVault\"}]", stamp: "20261201T060000")
        try save("audit", "null", stamp: "20261202T060000")
        let inputs = try report().loadInputs(for: Set(SectionID.allCases))
        XCTAssertTrue(inputs.auditFindings.isEmpty)
        XCTAssertTrue(inputs.auditNotRead)
    }

    private func save(_ kind: String, _ text: String, stamp: String) throws {
        let dir = data.appendingPathComponent(kind, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data(text.utf8).write(to: dir.appendingPathComponent("\(kind)_\(stamp).json"))
    }

    // MARK: - The newest summary

    /// A peer a few time zones ahead dates today's file tomorrow. It is still the newest, for the
    /// HTML and fleet reports' check that the newest one reads; a date past that is planted.
    func testANewestSummaryDatedALittleAheadIsStillTheNewest() throws {
        let now = try XCTUnwrap(SummaryJSONParser.dateFormatter.date(from: "2026-01-12"))
            .addingTimeInterval(12 * 3600)
        let files = ["10", "13", "20"].map {
            data.appendingPathComponent("summary_2026-01-\($0).json")
        }
        XCTAssertEqual(
            SummaryJSONParser.newestSummaryFile(in: files, now: now)?.lastPathComponent,
            "summary_2026-01-13.json")
    }

    // MARK: - The error that ends a run

    /// A run that read nothing says what it was refused at the moment it ends, and shows the
    /// folder without a line break a peer's folder name could carry. The shared record belongs to
    /// the next report, which clears it as it starts.
    func testTheNoCachedDataErrorKeepsItsRefusalsAndShowsNoLineBreak() async throws {
        let forged = FileManager.default.temporaryDirectory.appendingPathComponent(
            "jrc-refused-\(UUID().uuidString)\n[error] forged", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: forged) }
        let folder = forged.appendingPathComponent("policy-status/policy-status_20261019T080000.json")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let config = try ConfigLoader.loadFromString("sheets: {only: [Policy Health]}")
        let engine = ReportEngine(
            config: config, dataDir: forged, workspace: try WorkspaceID(validating: "refused"))
        do {
            _ = try await engine.generateReport(
                outputURL: root.appendingPathComponent("refused.xlsx"),
                locateJamfCLI: { nil }, onLine: { _ in })
            return XCTFail("the only snapshot was refused, so there was nothing to write")
        } catch {
            BoundedFile.resetSizeRefusals()
            let text = error.englishDescription
            XCTAssertTrue(
                text.contains("the policy-status snapshot was not read: not a regular file"), text)
            XCTAssertFalse(text.contains("\n"), text)
            XCTAssertTrue(text.contains("[error] forged"), "the name stays, on one line: \(text)")
        }
    }

    /// The other error that names the data folder shows it on one line too.
    func testTheIntegrityViolationShowsTheFolderOnOneLine() {
        let folder = URL(fileURLWithPath: "/tmp/jrc-refused\n[error] forged", isDirectory: true)
        var summary = SnapshotManifest.WorkspaceVerificationSummary()
        summary.mismatch = 1
        let text = ReportEngineError.snapshotIntegrityViolation(summary: summary, dataDir: folder)
            .englishDescription
        XCTAssertFalse(text.contains("\n"), text)
        XCTAssertTrue(text.contains("[error] forged"), text)
    }
}
