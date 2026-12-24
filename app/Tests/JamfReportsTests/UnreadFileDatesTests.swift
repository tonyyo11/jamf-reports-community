import XCTest
@testable import JamfReports

/// A file's name dates data only when the file was read. Nine places said when data was
/// collected: the Devices and mobile loaders (`DeviceInventoryLinkTests`,
/// `FleetDeviceStoreTests`), and here the HTML report's sources, server health, Protect,
/// Groups, the workbook's "Data as of", Audit, Compliance Benchmarks and DDM Blueprints. The
/// tenth, the Protect and Security Cloud list dates, is in `FleetDeviceStoreTests`.
@MainActor
final class UnreadFileDatesTests: XCTestCase {
    private var dir: URL!
    private let now = Date()
    /// A file that reads, and a newer one that does not.
    private let old = "20260105T060000"
    private let new = "20260305T060000"

    override func setUp() async throws {
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("unread-dates-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: dir)
    }

    @discardableResult
    private func file(_ kind: String, _ stamp: String, _ text: String) throws -> URL {
        let folder = dir.appendingPathComponent(kind, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("\(kind)_\(stamp).json")
        try Data(text.utf8).write(to: url)
        return url
    }

    private func date(_ url: URL) throws -> Date {
        try XCTUnwrap(FileManager.snapshotDate(of: url))
    }

    func testTheHtmlReportListsNoSourceItDidNotRead() throws {
        let kinds = ["ea-results", DeploymentHealth.Source.appInstallers.kind,
                     DeploymentHealth.Source.patchPolicy.kind]
        let labels = ["Extension attribute results", "App Installers deployments",
                      "Patch policies"]
        let config = try ConfigLoader.loadFromString("""
            security_agents:
              - name: Agent
                column: Agent EA
                connected_value: Running
            """)
        func listed() -> [String] {
            HtmlReport(config: config, dataDir: dir)
                .loadInputs(for: Set(SectionID.allCases)).sources
                .map(\.label).filter(labels.contains)
        }
        for kind in kinds { try file(kind, old, "[]") }
        XCTAssertEqual(listed(), labels, "a file that reads is a source")
        for kind in kinds { try file(kind, new, "{") }
        XCTAssertEqual(listed(), [])
    }

    func testTheHtmlReportDatesDeploymentsByTheFileItRead() throws {
        let kind = DeploymentHealth.Source.patchPolicy.kind
        let read = try file(kind, old, "[]")
        try Data("[]".utf8).write(to: dir.appendingPathComponent("\(kind)_\(new).json"))
        let sources = HtmlReport(config: ReportConfig().withDefaults(), dataDir: dir)
            .loadInputs(for: Set(SectionID.allCases)).sources
        XCTAssertEqual(sources.first { $0.kind == kind }?.date, try date(read))
    }

    /// Another Mac publishes a newer copy of each of `files`, after the report read them.
    private func publishNewer(_ files: [URL]) throws {
        for url in files {
            let kind = url.deletingLastPathComponent().lastPathComponent
            let newer = try file(kind, new, String(contentsOf: url, encoding: .utf8))
            XCTAssertEqual(
                FileManager.newestSnapshotURL(kind: kind, in: dir)?.lastPathComponent,
                newer.lastPathComponent, "the newest on disk")
        }
    }

    func testANewerDeploymentFileDoesNotDateTheRowsReadBeforeIt() throws {
        let read = try DeploymentHealth.Source.allCases.map { try file($0.kind, old, "[]") }
        let loaded = DeploymentHealth.loadWithTitles(dataDir: dir)
        try publishNewer(read)
        let sources = HtmlReport(config: ReportConfig().withDefaults(), dataDir: dir)
            .deploymentSources(loaded.states, files: loaded.files)
        XCTAssertEqual(sources.map(\.kind), DeploymentHealth.Source.allCases.map(\.kind))
        XCTAssertEqual(sources.map(\.date), try read.map(date))
    }

    /// One workbook run reads a file once, for every tab that shows it.
    func testANewerFileDoesNotDateATabWrittenFromTheOneReadBeforeIt() throws {
        let read = try file(
            "security", old, #"[{"section":"summary","data":{"total_devices":2}}]"#)
        let dash = try dashboard()
        try dash.writeSecurity()
        try publishNewer([read])
        try dash.writeExecutiveSummary()
        let subtitle = try XCTUnwrap(
            strings(dash, "Executive Summary").first { $0.contains("Generated:") })
        XCTAssertTrue(subtitle.hasSuffix("Data as of: \(try day(read))"), subtitle)
    }

    /// Of two kinds, one read and since replaced, one not read: the replacement dates neither.
    func testANewerFileOfAKindReadDoesNotDateOneNotReadYet() throws {
        let security = try file(
            "security", old, #"[{"section":"summary","data":{"total_devices":2}}]"#)
        let dash = try dashboard()
        try dash.writeSecurity()
        let patch = try file("patch-status", "20260205T060000", "[]")
        try publishNewer([security])
        XCTAssertEqual(
            dash.latestSnapshotDate(names: ["security", "patch-status"]), try date(patch))
    }

    /// A tab is dated by its own pick, not by one another tab made later of one of its spellings.
    func testATabIsDatedByItsOwnPickOfAKindWithTwoSpellings() throws {
        let row = #"[{"title":"T","id":"1","on_latest":1,"on_other":0,"total":1,"latest":"1.0"}]"#
        let read = try file("patch-status", old, row)
        let dash = try dashboard()
        let names = ["patch-status", "patch_status"]
        _ = dash.loadLatestTyped(names: names, as: [PatchStatusRow].self)
        try publishNewer([read])
        _ = dash.loadLatestTyped(names: ["patch-status"], as: [PatchStatusRow].self)
        XCTAssertEqual(dash.latestSnapshotDate(names: names), try date(read))
    }

    /// A file that could not be read gave no rows, so it dates none.
    func testAFileWhoseReadFailedDatesNothing() throws {
        let target = try file("elsewhere", old, "[]")
        let folder = dir.appendingPathComponent("security", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: folder.appendingPathComponent("security_\(new).json"), withDestinationURL: target)
        let dash = try dashboard()
        XCTAssertNil(dash.loadLatestTyped(names: ["security"], as: [SecurityReportItem].self))
        XCTAssertNil(dash.latestSnapshotDate(names: ["security"]))
    }

    /// Only a kind this run read is dated by its pick; any other by the newest file, as before.
    func testAKindNoTabHasReadYetIsDatedByItsNewestFile() throws {
        try file("security", old, #"[{"section":"summary","data":{"total_devices":2}}]"#)
        let patch = try file("patch-status", new, "[]")
        let dash = try dashboard()
        XCTAssertEqual(dash.latestSnapshotDate(names: ["patch-status"]), try date(patch))
        try dash.writeSecurity()
        XCTAssertEqual(
            dash.latestSnapshotDate(names: ["security", "patch-status"]), try date(patch))
        XCTAssertNil(dash.latestSnapshotDate(names: ["overview"]))
    }

    /// The Audit screen's loader drops a file it cannot read, so the screen asks the folder.
    func testAKindWithAFileNotReadStillHoldsASnapshot() throws {
        let folder = dir.appendingPathComponent("audit", isDirectory: true)
        XCTAssertFalse(FileManager.holdsSnapshot(in: folder), "no folder")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        XCTAssertFalse(FileManager.holdsSnapshot(in: folder), "empty folder")
        let cut = try file("audit", old, "{")
        XCTAssertTrue(FileManager.holdsSnapshot(in: folder), "cut off")
        try FileManager.default.removeItem(at: cut)
        try FileManager.default.createSymbolicLink(
            at: cut, withDestinationURL: dir.appendingPathComponent("elsewhere.json"))
        XCTAssertTrue(FileManager.holdsSnapshot(in: folder), "a link")
    }

    /// The Audit's "not read" states ask each kind's own folder, not the data folder.
    func testTheAuditAsksEachKindsOwnFolder() throws {
        let fixture = try FleetScopeWorkspace(profile: "unreadaudit", test: self)
        let folder = fixture.dataDir.appendingPathComponent("audit", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("{".utf8)
            .write(to: folder.appendingPathComponent("audit_20261222T120000.json"))
        let held = AuditView.heldSnapshots(fixture.profile)
        XCTAssertTrue(held.audit)
        XCTAssertFalse(held.platform)
        XCTAssertFalse(held.hygiene)
    }

    /// The Protect-only report builds its own source list.
    func testAProtectOnlyReportListsNoSourceItDidNotRead() throws {
        let config = try ConfigLoader.loadFromString("profiles:\n  protect: lab\n")
        let workspace = try WorkspaceID(validating: "lab")
        let kinds = ["protect-computers", "protect-alerts"]
        let both = ["Protect agents", "Protect alerts"]
        func listed(_ sections: Set<SectionID> = Set(SectionID.allCases)) -> [String] {
            HtmlReport(config: config, dataDir: dir, workspace: workspace)
                .loadInputs(for: sections).sources.map(\.label)
        }
        for kind in kinds { try file(kind, old, "[]") }
        XCTAssertEqual(listed(), both, "read, with no computers")
        try file("protect-computers", "20260205T060000", #"[{"uuid":"a"}]"#)
        XCTAssertEqual(listed(), both, "read, with computers")
        XCTAssertEqual(listed([.protectAgents]), ["Protect agents"], "alerts were not read")
        for kind in kinds { try file(kind, new, "{") }
        XCTAssertEqual(listed(), [])
    }

    func testServerHealthGivesNoDateForAKindItDidNotRead() throws {
        let kind = ReportEngine.adeDevicesKind
        func fact() -> (ServerHealth.FactState, asOf: Date?) {
            ServerHealth.loadFact(kind: kind, dataDir: dir, now: now, maxAgeHours: nil) {
                _, _ in nil
            }
        }
        func asOf() -> Date? { fact().asOf }
        try file(kind, old, "{")
        XCTAssertNil(asOf(), "unreadable")
        try file(kind, new, "[]")
        XCTAssertNil(asOf(), "read, and not the shape")
        let denied = try file(kind, "20260306T060000", "[]")
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: denied.path)
        XCTAssertNil(asOf(), "there and not openable")
        StateFileStore(directory: dir.appendingPathComponent("state")).record(
            .failed(exitCode: 1), report: kind, at: now,
            cause: FailureCause(kind: .notConfiguredOnServer, names: [], hint: nil, exitCode: 1))
        XCTAssertNil(asOf(), "not configured: nothing was read")
        guard case .notConfigured = fact().0 else { return XCTFail("\(fact().0)") }
    }

    func testProtectDatesThePageByAFileItRead() throws {
        let overview = try file("protect-overview", old, "[]")
        let alerts = try file("protect-alerts", new, "{")
        let mixed = ProtectDashboardService.load(
            overviewURL: overview, alertsURL: alerts, computersURL: nil)
        XCTAssertEqual(mixed.snapshotDate, try date(overview))
        XCTAssertEqual(mixed.cacheSource, .stale(at: try date(overview)),
                       "old data read beside an unread file is still old")
        let unread = ProtectDashboardService.load(
            overviewURL: nil, alertsURL: alerts, computersURL: nil)
        XCTAssertNil(unread.snapshotDate)
        XCTAssertFalse(unread.cacheSource.shouldDisplayBanner, "not \"never fetched\"")
    }

    func testGroupsDatesThePageByAFileItRead() throws {
        let computers = try file("classic-computer-groups", old, "[]")
        let mobile = try file("classic-mobile-device-groups", new, "{")
        let snapshot = GroupInventoryService.load(
            searchesURL: nil, computerGroupsURL: computers, mobileGroupsURL: mobile)
        XCTAssertEqual(snapshot.snapshotDate, try date(computers))
        let searches = try file("advanced-mobile-device-searches", new, "{")
        XCTAssertEqual(
            GroupInventoryService.load(
                searchesURL: searches, computerGroupsURL: computers,
                mobileGroupsURL: nil).snapshotDate,
            try date(computers))
        let damaged = try file("classic-computer-groups", new, "{")
        let kept = try file("classic-mobile-device-groups", old, "[]")
        XCTAssertEqual(
            GroupInventoryService.load(
                searchesURL: nil, computerGroupsURL: damaged,
                mobileGroupsURL: kept).snapshotDate,
            try date(kept))
        let unread = GroupInventoryService.load(
            searchesURL: nil, computerGroupsURL: damaged, mobileGroupsURL: nil)
        XCTAssertNil(unread.snapshotDate)
        XCTAssertFalse(unread.cacheSource.shouldDisplayBanner, "not \"never fetched\"")
    }

    func testBenchmarksDatesThePageByAFileItRead() throws {
        let rules = try file("compliance-rules", old, "[]")
        let devices = try file("compliance-devices", new, "{")
        XCTAssertEqual(
            ComplianceBenchmarksService.load(rulesURL: rules, devicesURL: devices).snapshotDate,
            try date(rules))
        XCTAssertNil(
            ComplianceBenchmarksService.load(rulesURL: nil, devicesURL: devices).snapshotDate)
        let damaged = try file("compliance-rules", new, "{")
        let kept = try file("compliance-devices", old, "[]")
        XCTAssertEqual(
            ComplianceBenchmarksService.load(rulesURL: damaged, devicesURL: kept).snapshotDate,
            try date(kept))
    }

    func testDDMDatesThePageByAFileItRead() throws {
        let blueprints = try file("blueprint-status", old, "[]")
        let declarations = try file("ddm-status", new, "{")
        XCTAssertEqual(
            DDMBlueprintService.load(
                blueprintsURL: blueprints, declarationsURL: declarations).snapshotDate,
            try date(blueprints))
        XCTAssertNil(
            DDMBlueprintService.load(
                blueprintsURL: nil, declarationsURL: declarations).snapshotDate)
        let damaged = try file("blueprint-status", new, "{")
        let kept = try file("ddm-status", old, "[]")
        XCTAssertEqual(
            DDMBlueprintService.load(
                blueprintsURL: damaged, declarationsURL: kept).snapshotDate,
            try date(kept))
    }

    /// Audit, Protect, Groups and Outreach ask this one rule. Outreach's own case is in
    /// `DeviceInventoryLinkTests`.
    func testNeverFetchedIsSaidOnlyWhenNoFileIsThere() {
        XCTAssertEqual(
            CacheSource.from(snapshotDate: nil, kind: "audit", unread: false), .neverFetchedLive)
        XCTAssertFalse(
            CacheSource.from(snapshotDate: nil, kind: "audit", unread: true).shouldDisplayBanner)
        XCTAssertEqual(
            ProtectDashboardService.load(overviewURL: nil, alertsURL: nil, computersURL: nil)
                .cacheSource,
            .neverFetchedLive)
        XCTAssertEqual(
            GroupInventoryService.load(
                searchesURL: nil, computerGroupsURL: nil, mobileGroupsURL: nil).cacheSource,
            .neverFetchedLive)
    }

    private func dashboard() throws -> CoreDashboard {
        CoreDashboard(
            config: try ConfigLoader.loadFromString("{}"), dataDir: dir, workbook: Workbook())
    }

    private func strings(_ dash: CoreDashboard, _ sheet: String) throws -> [String] {
        try XCTUnwrap(dash.workbook.sheet(named: sheet)?.dedupedCells, "no \(sheet)")
            .compactMap { cell in
                if case .string(let text) = cell.value { return text }
                return nil
            }
    }

    /// The "Data as of" day of an Executive Summary written over `dir`.
    private func summaryDay() throws -> String {
        let dash = try dashboard()
        try dash.writeExecutiveSummary()
        let subtitle = try XCTUnwrap(
            strings(dash, "Executive Summary").first { $0.contains("Generated:") })
        return subtitle.components(separatedBy: "Data as of: ").dropFirst().first ?? ""
    }

    private func day(_ url: URL) throws -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd"
        return format.string(from: try date(url))
    }

    func testTheExecutiveSummaryIsDatedByTheFilesItsFiguresCameFrom() throws {
        let patch = try file("patch-status", old, """
            [{"title":"T","id":"1","on_latest":1,"on_other":0,"total":1,"latest":"1.0",
              "compliance_pct":"100"}]
            """)
        try file("security", new, "{")
        try file("device-compliance", new, "{")
        XCTAssertEqual(try summaryDay(), try day(patch), "security and compliance unread")
    }

    func testTheExecutiveSummaryIgnoresADamagedPatchOrComplianceFile() throws {
        let security = try file(
            "security", old, #"[{"section":"summary","data":{"total_devices":2}}]"#)
        try file("patch-status", new, "{")
        try file("device-compliance", new, "{")
        XCTAssertEqual(try summaryDay(), try day(security))
    }

    /// The newest compliance file may be saved under either spelling.
    func testTheExecutiveSummaryDatesComplianceByTheSpellingItRead() throws {
        try file("device-compliance", old, "{")
        let read = try file(
            "device_compliance", new, #"[{"name":"A","serial":"S1","managed":true}]"#)
        XCTAssertEqual(try summaryDay(), try day(read))
    }

    func testADamagedMobileInventoryDatesNothing() throws {
        let inventory = try file("mobile-devices-list", new, "{")
        let snapshot = MobileFleetService.load(
            listURL: nil, inventoryURL: inventory, profilesURL: nil)
        XCTAssertNil(snapshot.snapshotDate)
        XCTAssertNil(snapshot.rowsDate)
    }

    func testAnUnreadableScanTabHasNoDataDate() throws {
        try file("patch-device-failures", new, "{")
        let dash = try dashboard()
        XCTAssertThrowsError(try dash.writePatchFailures())
        let cells = try strings(dash, "Patch Failures")
        XCTAssertTrue(cells.contains { $0.contains("Generated:") }, "\(cells)")
        XCTAssertFalse(cells.contains { $0.contains("Data as of") }, "\(cells)")
    }

    /// A group analysis that lands while the screen loads, and that the read rejects, is "not
    /// read", not "Never": whether a file is there is asked after the read. The order sits inside
    /// the view's own load, so the source is read.
    func testAuditAsksForAGroupAnalysisFileAfterReadingIt() throws {
        let view = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/JamfReports/Views/AuditView.swift")
        let source = try String(contentsOf: view, encoding: .utf8)
        let read = try XCTUnwrap(source.range(of: #"type: "group-tools-analyze""#))
        let after = source[read.upperBound...]
        XCTAssertTrue(after.contains("Self.heldSnapshots(loadProfile)"))
        XCTAssertTrue(after.contains("heldAfter.hygiene"))
    }

    /// The two branches sit inside the view's own load, so the source is read.
    func testAuditKeepsNoRunDateForAFileItDidNotRead() throws {
        let view = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/JamfReports/Views/AuditView.swift")
        let lines = try String(contentsOf: view, encoding: .utf8).components(separatedBy: "\n")
        for (flag, assignment) in [
            ("auditNotRead = true", "lastAuditDate = nil"),
            ("hygieneNotRead = true", "lastHygieneDate = nil"),
        ] {
            let at = try XCTUnwrap(lines.firstIndex { $0.contains(flag) }, flag)
            let branch = lines[at...].prefix { $0.trimmingCharacters(in: .whitespaces) != "}" }
            XCTAssertTrue(
                branch.contains { $0.trimmingCharacters(in: .whitespaces) == assignment }, flag)
        }
        let source = lines.map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: " ")
        for wiring in [
            #"auditNotRead ? L("Last audit: not read")"#,
            #"hygieneNotRead ? L("Last analysis: not read")"#,
            "unread: auditNotRead)", "unread: hygieneNotRead)",
            "auditSnapshots.first != nil || held.audit",
            "hygieneSnapshots.first != nil || heldAfter.hygiene",
            // The folders are asked off the main thread, through the screens' one loader with the
            // load's own `superseded()`: what a switch or a newer load left behind lands nothing
            // (`ReadSequenceTests` holds the loader to that).
            "guard let held = await ScreenLoad.paint( stillCurrent: { !superseded() }, "
                + "read: { Self.heldSnapshots(loadProfile) } ) else { return }",
            "nonisolated static func heldSnapshots(",
            #"return ( holds("audit"), holds(ReportEngine.platformAuditKind), "#
                + #"holds("group-tools-analyze"), nil)"#,
            // With no audit at all, an unread Platform checks file still gets its notice.
            // With no audit at all the Platform findings still show, and an unread file of
            // theirs still gets its notice.
            "findings = AuditRows.merged([], platform: platformNow ?? []) platformStamp = stamp "
                + "platformChecksNotRead = [.snapshot, .unknown].contains(platformSource) "
                + "&& platformNow == nil "
                + "&& held.platform }",
        ] {
            XCTAssertTrue(source.contains(wiring), wiring)
        }
    }
}
