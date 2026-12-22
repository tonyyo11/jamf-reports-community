import XCTest
@testable import JamfReports

/// The typed list readers: a jamf-cli list file that holds `null` (what a command can print for
/// an empty list; captured for Jamf School, while Jamf Pro's computer list printed `[]`) reads as
/// no rows, as `[]` does, except in a kind of `ReportEngine.emptyIsNeverNullKinds`.
/// One class per reader family; each test saves the bytes `null` where the reader looks and reads
/// them back through the reader's own entry point.
final class NullListProtectReaderTests: NullListSnapshotCase {

    /// The Protect tab's loader: all four lists `null` is a readable, empty Protect.
    func testTheProtectDashboardReadsNullFilesAsNoRows() throws {
        for kind in ["protect-overview", "protect-alerts", "protect-computers", "protect-plans"] {
            try save(kind, "null")
        }
        let snapshot = ProtectDashboardService.load(dataDir: dataDir)
        XCTAssertTrue(snapshot.isDetected, "a readable empty Protect is detected")
        XCTAssertEqual(snapshot.unreadableKinds, [])
        XCTAssertEqual(snapshot.totalComputers, 0)
    }

    /// The HTML report's Protect agents section: no computers, not "could not be read".
    func testTheHtmlReportReadsANullProtectComputersFileAsNoComputers() throws {
        try save("protect-computers", "null")
        var config = ReportConfig().withDefaults()
        config.protect = ProtectConfig(enabled: true, profile: nil)
        guard case .noComputers = HtmlReport(config: config, dataDir: dataDir).loadProtectAgents()
        else { return XCTFail("a null protect-computers file is no computers") }
    }

    /// The workbook's Protect agents block: no "[warn] ... could not be read" line.
    func testTheWorkbookDoesNotWarnForANullProtectComputersFile() throws {
        try save("protect-computers", "null")
        let sink = NullListLineSink()
        let dash = CoreDashboard(
            config: try ConfigLoader.loadFromString(""), dataDir: dataDir, workbook: Workbook(),
            onLine: { sink.add($0.text) })
        _ = dash.protectAgentHealth()
        XCTAssertEqual(sink.lines.filter { $0.contains("could not be read") }, [])
    }
}

/// Collects the lines a dashboard reports, from any thread.
final class NullListLineSink: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [String] = []
    func add(_ line: String) { lock.lock(); stored.append(line); lock.unlock() }
    var lines: [String] { lock.lock(); defer { lock.unlock() }; return stored }
}

/// Mobile and School device lists: `mobile-devices-list` holding `null` is a collected list with
/// no devices, not an unreadable file.
final class NullListMobileReaderTests: NullListSnapshotCase {

    func testTheMobileLoaderReadsANullDeviceListAsCollectedWithNoDevices() throws {
        try save(MobileFleetService.deviceKind, "null")
        let snapshot = MobileFleetService.load(dataDir: dataDir)
        XCTAssertFalse(snapshot.inventoryUnreadable, "a null list is not a failed read")
        XCTAssertTrue(snapshot.inventoryCollected)
        XCTAssertTrue(snapshot.isDetected)
        XCTAssertEqual(snapshot.lightDevices.count, 0)
    }

    func testTheRowDecodersTakeNullAsNoRows() throws {
        let null = Data("null".utf8)
        XCTAssertEqual(try MobileFleetService.inventoryRows(decoding: null).count, 0)
        XCTAssertEqual(try MobileFleetService.listRows(decoding: null).count, 0)
        XCTAssertThrowsError(try MobileFleetService.listRows(decoding: Data("nul".utf8)))
    }

    /// The same answers the empty list gives: none of these readers tells `null` from `[]`.
    func testTheFiguresAndScanReadNullAsTheyReadAnEmptyList() {
        let (null, empty) = (Data("null".utf8), Data("[]".utf8))
        XCTAssertEqual(MobileFleetService.deviceCount(fromMobileDevicesListData: null), 0)
        XCTAssertEqual(MobileFinding.updateErrors(in: null) == nil,
                       MobileFinding.updateErrors(in: empty) == nil)
        func summary(_ data: Data) -> MobileSummary? {
            MobileSummary.fromMobileDevicesList(
                data, latestByFeed: [:], staleDays: 30, now: Date(timeIntervalSince1970: 0))
        }
        XCTAssertEqual(summary(null), summary(empty))
    }

    /// A login limited to some sites sees fewer mobile devices than the overview counts; a
    /// saved `null` list is 0 seen, as the empty list is.
    func testASiteScopeCheckReadsANullMobileListAsNoDevicesSeen() throws {
        let overview = [("Managed Computers", 0), ("Managed Devices", 3)].map {
            ["section": "Fleet", "resource": $0.0, "value": $0.1] as [String: Any]
        }
        try GoldenFleetWorkspace.writeSnapshot(
            kind: "overview", dataDir: dataDir, at: Date(), rows: overview)
        try save("computers", "[]")
        try save(MobileFleetService.deviceKind, "null")
        ReportEngine.recordSiteScope(
            workspacePaths: WorkspacePaths.self, profile: "testonly-null-mobile",
            auth: .other("password"), dataDir: dataDir,
            savedKinds: ["overview", "computers", MobileFleetService.deviceKind],
            onLine: { _ in })
        let record = SiteScopeRecord.loadRecord(
            stateDir: dataDir.appendingPathComponent("state", isDirectory: true))
        XCTAssertNotNil(record?.scope.summary, "0 of 3 devices seen is a site-limited login")
    }
}

/// Health Audit and the per-device scan: the `computers` list the scan reads is captured printing
/// `[]`, and `duplicate-serials` and the scan's own kinds (written by the app from an encoder)
/// print `[]` too: a `null` in any of them is unreadable, not a fleet of no Macs or a clean verdict.
final class NullListScanReaderTests: NullListSnapshotCase {

    /// `duplicate-serials` is captured printing `[]`, and "no duplicates" is a verdict the screen
    /// states: a `null` file is an unreadable one, `[]` the answer with no duplicates.
    func testTheDuplicateSerialsTableDoesNotReadANullFileAsNoDuplicates() throws {
        try save("duplicate-serials", "null")
        XCTAssertTrue(DuplicateSerialService.load(dataDir: dataDir).readFailed)
        try save("duplicate-serials", "[]", stamp: "20261202T060000")
        let clean = DuplicateSerialService.load(dataDir: dataDir)
        XCTAssertFalse(clean.readFailed)
        XCTAssertTrue(clean.isDetected)
        XCTAssertEqual(clean.groups.count, 0)
    }

    func testTheDDMCountDoesNotReadANullComputersListAsNoComputers() throws {
        try save("computers", "null")
        XCTAssertNil(DDMDeviceStatusService.fleetDDMCounts(dataDir: dataDir), "unreadable, not 0")
        try save("computers", "[]", stamp: "20261202T060000")
        let counts = DDMDeviceStatusService.fleetDDMCounts(dataDir: dataDir)
        XCTAssertEqual(counts?.enabled, 0)
        XCTAssertEqual(counts?.total, 0)
    }

    func testTheScanTargetsOfANullComputersListAreUnreadableNotNone() throws {
        XCTAssertNil(DeviceScanPasses.scanTargets(from: Data("null".utf8)))
        let found = try XCTUnwrap(DeviceScanPasses.scanTargets(from: Data("[]".utf8)))
        XCTAssertEqual(found.targets.count, 0)
        XCTAssertEqual(found.unsafe, 0)
        XCTAssertNil(DeviceScanPasses.scanTargets(from: Data("nul".utf8)))
    }

    func testTheAppWrittenScanKindsStayStrictAboutNull() throws {
        try save(DDMDeviceStatusService.kind, "null")
        try save(MDMCommandHealthService.kind, "null")
        XCTAssertTrue(DDMDeviceStatusService.load(dataDir: dataDir).readFailed)
        XCTAssertTrue(MDMCommandHealthService.load(dataDir: dataDir).readFailed)
    }
}

/// The report engine's own inputs: the daily summary, the HTML report's counts, the OS chart and
/// the sheets each read a saved `null` list exactly as they read `[]`. Each case builds the same
/// workspace twice, the list under test saved once as `null` and once as `[]`, and compares.
final class NullListEngineReaderTests: NullListSnapshotCase {

    private let now = Date()

    /// A workspace with a security report and a computers snapshot, and `kind` saved as `text`
    /// (not saved at all when `text` is nil).
    private func workspace(kind: String, text: String?) throws -> URL {
        let dir = dataDir.deletingLastPathComponent().appendingPathComponent("ws-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("data", isDirectory: true)
        var report = GoldenFleetWorkspace.securitySummaryPayload(
            total: 2, filevault: 1, sip: 2, firewall: 1, gatekeeper: 2)
        report.append(GoldenFleetWorkspace.securityDeviceRow(
            name: "mac-1", serial: "NULLLIST01", osVersion: "15.4.1", fileVault: "ENCRYPTED",
            sip: "ENABLED", firewall: true, gatekeeper: "APP_STORE"))
        report.append(GoldenFleetWorkspace.securityDeviceRow(
            name: "mac-2", serial: "NULLLIST02", osVersion: "15.4.1", fileVault: "UNENCRYPTED",
            sip: "ENABLED", firewall: false, gatekeeper: "APP_STORE"))
        if kind == "security" {
            // The summary falls back to the inventory summary for the Mac total.
            _ = try GoldenFleetWorkspace.writeSnapshot(
                kind: "inventory-summary", dataDir: dir, at: now,
                rows: [["os_version": "15.4.1", "count": 2]])
        } else {
            _ = try GoldenFleetWorkspace.writeSnapshot(
                kind: "security", dataDir: dir, at: now, rows: report)
        }
        guard let text else { return dir }
        let kindDir = dir.appendingPathComponent(kind, isDirectory: true)
        try FileManager.default.createDirectory(at: kindDir, withIntermediateDirectories: true)
        try Data(text.utf8).write(
            to: kindDir.appendingPathComponent("\(kind)_\(GoldenFleetClock.stamp(now)).json"))
        return dir
    }

    /// What emitting the day's summary for a workspace wrote, and the summary if one exists.
    private func emitted(_ dir: URL) throws -> (ReportEngine.SummaryEmitOutcome, DailySummary?) {
        let summaries = dir.deletingLastPathComponent().appendingPathComponent("summaries")
        let outcome = ReportEngine(config: ReportConfig().withDefaults(), dataDir: dir)
            .emitSummaryJSON(summariesDir: summaries, day: now)
        return (outcome, try SummaryJSONParser.parseDirectory(summaries).first)
    }

    /// The day's summary as sorted JSON, for a workspace.
    private func summary(_ dir: URL) throws -> String {
        let parsed = try XCTUnwrap(try emitted(dir).1, "no summary written")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return String(decoding: try encoder.encode(parsed), as: UTF8.self)
    }

    func testTheDailySummaryReadsANullListAsItReadsAnEmptyOne() throws {
        for kind in ["security", "patch-status"] {
            let null = try summary(try workspace(kind: kind, text: "null"))
            let empty = try summary(try workspace(kind: kind, text: "[]"))
            XCTAssertEqual(null, empty, kind)
        }
    }

    /// The stale count and the OS share are not read from a `null` compliance or inventory list:
    /// they stay unknown, as for a kind never collected, and do not become a measured 0.
    func testANullComplianceOrInventoryListIsUnknownNotAMeasuredZero() throws {
        for kind in ["device-compliance", "inventory-summary"] {
            let never = try summary(try workspace(kind: kind, text: nil))
            XCTAssertEqual(try summary(try workspace(kind: kind, text: "null")), never, kind)
        }
    }

    /// An empty compliance list on a fleet that has Macs stays the measured zero it was: only a
    /// `null` list is unread. (The Mac total comes from the security snapshot here.)
    func testAnEmptyComplianceListOnAFleetWithMacsStaysAMeasuredZeroStaleCount() throws {
        let day = try XCTUnwrap(
            try emitted(try workspace(kind: "device-compliance", text: "[]")).1)
        XCTAssertEqual(day.staleCount, 0)
        XCTAssertNotNil(day.staleRule)
    }

    /// A workspace with no Macs (a mobile-only or new tenant) never reaches the two readers:
    /// with no mobile devices either it has no summary to write, and with mobile devices every
    /// Mac figure is nil. So neither list changes a figure, an alert or a label there, whatever
    /// it holds (nothing, `[]` or `null`).
    func testAWorkspaceWithNoMacsDoesNotReadTheComplianceOrInventoryList() throws {
        func noMacs(mobile: Bool, lists text: String?) throws
            -> (ReportEngine.SummaryEmitOutcome, DailySummary?) {
            let dir = dataDir.deletingLastPathComponent()
                .appendingPathComponent("ws-\(UUID().uuidString)", isDirectory: true)
                .appendingPathComponent("data", isDirectory: true)
            _ = try GoldenFleetWorkspace.writeSnapshot(
                kind: "security", dataDir: dir, at: now,
                rows: GoldenFleetWorkspace.securitySummaryPayload(
                    total: 0, filevault: 0, sip: 0, firewall: 0, gatekeeper: 0))
            if mobile {
                _ = try GoldenFleetWorkspace.writeSnapshot(
                    kind: MobileFleetService.deviceKind, dataDir: dir, at: now,
                    rows: [["id": "1", "name": "Device 1", "serialNumber": "MSER1",
                            "deviceType": "iOS", "hardware": ["model": "iPad Air"]]])
            }
            if let text {
                for kind in ["device-compliance", "inventory-summary"] {
                    let folder = dir.appendingPathComponent(kind, isDirectory: true)
                    try FileManager.default.createDirectory(
                        at: folder, withIntermediateDirectories: true)
                    try Data(text.utf8).write(
                        to: folder.appendingPathComponent(
                            "\(kind)_\(GoldenFleetClock.stamp(now)).json"))
                }
            }
            return try emitted(dir)
        }
        for text in [nil, "[]", "null"] as [String?] {
            let none = try noMacs(mobile: false, lists: text)
            XCTAssertEqual(none.0, .nothingToSummarize, "no devices, lists \(text ?? "absent")")
            XCTAssertNil(none.1)
            let mobileOnly = try noMacs(mobile: true, lists: text)
            XCTAssertEqual(mobileOnly.0, .wrote, "mobile only, lists \(text ?? "absent")")
            let day = try XCTUnwrap(mobileOnly.1)
            XCTAssertNil(day.staleCount, "mobile only, lists \(text ?? "absent")")
            XCTAssertNil(day.osCurrentPct, "mobile only, lists \(text ?? "absent")")
        }
    }

    /// With no inventory summary the chart falls back to the day's OS-current share; a `null`
    /// list is an inventory summary with no rows, which draws nothing, as `[]` does.
    func testTheOSChartReadsANullInventorySummaryAsItReadsAnEmptyOne() throws {
        let day = try SummaryJSONParser.decode(Data(
            #"{"date":"2026-12-20","totalDevices":2,"osCurrentPct":80,"source":"jamf-cli"}"#.utf8))
        func chartExists(_ text: String) throws -> Bool {
            let dir = try workspace(kind: "inventory-summary", text: text)
            return ReportEngine(config: ReportConfig().withDefaults(), dataDir: dir)
                .osAdoptionBarData(summaries: [day]) != nil
        }
        XCTAssertFalse(try chartExists("null"))
        XCTAssertFalse(try chartExists("[]"))
        // Control: with no inventory summary at all the fallback bar draws, so the two above are
        // a chart that was refused, not one that never draws.
        try FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true)
        XCTAssertNotNil(
            ReportEngine(config: ReportConfig().withDefaults(), dataDir: dataDir)
                .osAdoptionBarData(summaries: [day]))
    }

    func testTheExtensionAttributeSheetsDoNotWarnForANullDefinitionList() throws {
        try save("computer-extension-attributes", "null")
        let sink = NullListLineSink()
        _ = EASheets.load(
            config: try ConfigLoader.loadFromString(
                "custom_eas:\n  - name: Lab User\n    column: Lab\n    type: text\n"),
            workbook: Workbook(), dataDir: dataDir, now: now, onLine: { sink.add($0.text) })
        XCTAssertEqual(sink.lines.filter { $0.contains("computer-extension-attributes") }, [])
    }

    func testTheDeviceComplianceSheetReadsANullListAsNoRows() throws {
        try save("device-compliance", "null")
        let workbook = Workbook()
        let dash = CoreDashboard(
            config: try ConfigLoader.loadFromString(""), dataDir: dataDir, workbook: workbook)
        XCTAssertNoThrow(try dash.writeDeviceCompliance(), "a null list is a sheet with no rows")
        XCTAssertNotNil(workbook.sheet(named: "Device Compliance"))
    }

    /// The dashboard's typed reader decodes whatever list type its caller names.
    func testTheDashboardsTypedReaderTakesANullListAsAnEmptyOne() throws {
        try save("security", "null")
        let dash = CoreDashboard(
            config: try ConfigLoader.loadFromString(""), dataDir: dataDir, workbook: Workbook())
        let rows = dash.loadLatestTyped(names: ["security"], as: [SecurityReportItem].self)
        XCTAssertEqual(rows?.count, 0)
        try save("security", "{}", stamp: "20261202T060000")
        let other = CoreDashboard(
            config: try ConfigLoader.loadFromString(""), dataDir: dataDir, workbook: Workbook())
        XCTAssertNil(other.loadLatestTyped(names: ["security"], as: [SecurityReportItem].self),
                     "an object is still not a list")
    }

    /// `patch-device-failures` is written by the app, with `[]` for a scan that found none, so a
    /// `null` side is a damaged file. Read as no rows, a damaged current side would show every
    /// failure clearing at once.
    func testPatchFailureDriftStaysStrictAboutANullSide() throws {
        for (current, baseline) in [("null", "[]"), ("[]", "null")] {
            let result = PatchFailureDrift.load(
                current: try writeKind(PatchFailureDrift.kind, current, stamp: "20261202T060000"),
                baseline: try writeKind(PatchFailureDrift.kind, baseline, stamp: "20261201T060000"),
                dataDir: dataDir, computers: ComputerDateIndex([]))
            XCTAssertThrowsError(try result.get(), "\(current) / \(baseline)")
        }
    }

    private func writeKind(_ kind: String, _ text: String, stamp: String) throws -> URL {
        try save(kind, text, stamp: stamp)
        return dataDir.appendingPathComponent(kind, isDirectory: true)
            .appendingPathComponent("\(kind)_\(stamp).json")
    }
}

/// The screens' own service readers (patch, security, compliance, groups, extension attributes,
/// policy health, update status, the score inputs). Each reads a list file holding `null` as it
/// reads `[]`; a case saves both and compares what the reader hands back.
final class NullListServiceReaderTests: NullListSnapshotCase {

    private func file(_ kind: String, _ text: String) throws -> URL {
        let url = dataDir.appendingPathComponent("\(kind)-\(text.count)", isDirectory: true)
            .appendingPathComponent("\(kind)_20261201T060000.json")
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        return url
    }

    /// `read` over a `null` file and over a `[]` file of `kind`: what the reader answered.
    private func pair<T>(_ kind: String, _ read: (URL) throws -> T) throws -> (null: T, empty: T) {
        (try read(try file(kind, "null")), try read(try file(kind, "[]")))
    }

    func testThePatchStatusReaderTakesANullListAsAnEmptyOne() throws {
        let (null, empty) = try pair("patch-status") { PatchStatusService.load(from: $0) }
        XCTAssertEqual(null == nil, empty == nil)
        XCTAssertEqual(null?.titles.count, empty?.titles.count)
    }

    /// The failures scan is written by the app, so a `null` file is damaged: it is not a scan
    /// with no failures (`devicesWithFailures` is nil when no scan was read, 0 for a clean one).
    func testThePatchFailuresFileStaysStrictAboutNull() throws {
        let titles = try file("patch-status", "[]")
        let damaged = PatchStatusService.load(
            from: titles, failuresURL: try file("patch-device-failures", "null"))
        XCTAssertNil(try XCTUnwrap(damaged).devicesWithFailures)
        let clean = PatchStatusService.load(
            from: titles, failuresURL: try file("patch-device-failures", "[]"))
        XCTAssertEqual(try XCTUnwrap(clean).devicesWithFailures, 0)
    }

    func testTheSecurityReadersTakeANullListAsAnEmptyOne() throws {
        let policy = SecurityControlPolicy()
        let posture = try pair("security") {
            (try? SecurityPostureService.load(from: $0, policy: policy, hardware: [:])) == nil
        }
        XCTAssertEqual(posture.null, posture.empty)
        let compliance = try pair("security") {
            CompliancePostureService.load(from: $0, policy: policy, hardware: [:]) == nil
        }
        XCTAssertEqual(compliance.null, compliance.empty)
    }

    func testTheGroupReaderTakesANullGroupListAsCollectedWithNoGroups() throws {
        let (null, empty) = try pair("classic-computer-groups") {
            GroupInventoryService.load(searchesURL: nil, computerGroupsURL: $0, mobileGroupsURL: nil)
                .isDetected
        }
        XCTAssertEqual(null, empty)
        XCTAssertTrue(null, "an empty group list is a collected one")
    }

    func testTheExtensionAttributeReaderTakesANullDefinitionListAsAnEmptyOne() throws {
        let (null, empty) = try pair("computer-extension-attributes") {
            ExtensionAttributeService.load(resultsURL: nil, definitionsURL: $0) == nil
        }
        XCTAssertEqual(null, empty)
    }

    /// These readers return nil for a `null` file with or without `nullAsEmptyList` (an empty list
    /// and a failed decode both leave no first report, and differ only in a log line), so this
    /// test cannot pin the conversion; `NullListDecodeScanTests` does, and fails when it is
    /// removed. What this one guards is that a `null` file never produces data.
    func testANullPolicyProfileOrUpdateFileNeverProducesData() throws {
        let policy = try pair("policy-status") { PolicyHealthService.load(policyURL: $0, profileURL: nil) == nil }
        XCTAssertEqual(policy.null, policy.empty)
        let profile = try pair("profile-status") { PolicyHealthService.load(policyURL: nil, profileURL: $0) == nil }
        XCTAssertEqual(profile.null, profile.empty)
        let update = try pair("update-status") { UpdateStatusService.load(from: $0) == nil }
        XCTAssertEqual(update.null, update.empty)
    }

    func testNeitherTheScoreRowDecoderNorTheSecurityRiskReaderTakesNullAsNoRows() {
        let null = Data("null".utf8)
        // The Jamf Pro computer list is captured printing `[]`, so a `null` there is damage.
        XCTAssertNil(ComputerScoreFacts.decodeSnapshot(null))
        XCTAssertEqual(ComputerScoreFacts.decodeSnapshot(Data("[]".utf8))?.count, 0)
        // `security-risk` is saved by the app after `reducingSecurityRisk`, which writes `[]` for
        // a `null` answer, so `null` in that file is damage.
        XCTAssertNil(SecurityRiskRow.rows(from: null))
        XCTAssertNil(SecurityRiskRow.rows(from: Data("nul".utf8)))
    }

    /// The Analyze Groups list is jamf-cli's stdout, saved as printed, with no captured empty
    /// form: `[]` is an analysis that found no unused group (a count of 0), and `null` is a file
    /// nobody can read, which gives no count, never "nothing unused".
    func testANullGroupAnalysisIsNotAnAnalysisThatFoundNothingUnused() throws {
        let groups = try file("classic-computer-groups", "[]")
        let null = GroupInventoryService.load(
            searchesURL: nil, computerGroupsURL: groups, mobileGroupsURL: nil,
            analysisURL: try file("group-tools-analyze", "null"))
        let empty = GroupInventoryService.load(
            searchesURL: nil, computerGroupsURL: groups, mobileGroupsURL: nil,
            analysisURL: try file("group-tools-analyze", "[]"))
        XCTAssertEqual(empty.unusedGroupCount, 0)
        XCTAssertNil(null.unusedGroupCount)
    }
}

/// `ea-results` is a jamf-cli list: `null` is no results, not a snapshot nobody can read. The
/// salvage ladder after it is for truncated files and still gets none for text that is not a list.
final class NullListEAResultReaderTests: NullListSnapshotCase {

    func testANullEAResultsSnapshotDecodesAsNoRows() {
        let decoded = EAResultRow.decodeSnapshot(Data("null".utf8))
        XCTAssertEqual(decoded.rows?.count, 0, decoded.reason)
        XCTAssertNil(EAResultRow.decodeSnapshot(Data("nul".utf8)).rows)
        XCTAssertNil(EAResultRow.decodeSnapshot(Data("{}".utf8)).rows)
    }

    func testTheExtensionAttributeSheetsDoNotWarnForANullResultsFile() throws {
        try save("ea-results", "null")
        let sink = NullListLineSink()
        _ = EASheets.load(
            config: try ConfigLoader.loadFromString(
                "custom_eas:\n  - name: Lab User\n    column: Lab\n    type: text\n"),
            workbook: Workbook(), dataDir: dataDir, now: Date(), onLine: { sink.add($0.text) })
        XCTAssertEqual(sink.lines.filter { $0.contains("ea-results") }, [])
    }
}
