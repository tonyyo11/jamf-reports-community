import XCTest
@testable import JamfReports

/// A workspace confirmed Protect-only that still holds Jamf Pro snapshots from before it dropped
/// Jamf Pro: nothing it reports, sends to a model or records may be sourced from them. The
/// workbook is gated at the plan (`CoreDashboard.protectOnly`); these are the other readers of
/// the same files. The leftover `security` fixture holds 101 devices and FileVault figures,
/// which no Protect source holds, so one in the output names a read of the leftover file.
@MainActor
final class ProtectOnlyLeftoverReadersTests: XCTestCase {
    private let ws = "leftover"
    private let protectOnly = "profiles:\n  protect: leftover\n"

    /// `name` is the profile; its folder is `ProfileName.pathComponent(name)`. `shared` makes the
    /// workspace a shared one, whose `profiles.protect` this Mac must have confirmed.
    private func makeWorkspace(
        name: String? = nil, shared: Bool = false
    ) throws -> (config: ReportConfig, configURL: URL, dataDir: URL) {
        let name = name ?? ws
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-leftover-\(UUID().uuidString)", isDirectory: true)
        let workspace = root.appendingPathComponent(
            ProfileName.pathComponent(name), isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
        addTeardownBlock {
            unsetenv("JRC_TEST_WORKSPACES_ROOT")
            try? FileManager.default.removeItem(at: root)
        }
        let configURL = workspace.appendingPathComponent("config.yaml")
        let text = (shared ? "shared_workspace:\n  enabled: true\n" : "") + protectOnly
        try text.write(to: configURL, atomically: true, encoding: .utf8)
        let dataDir = try WorkspacePaths.dataDir(for: name)
        for kind in ["overview", "security", "computers-v4"] {
            let folder = dataDir.appendingPathComponent(kind, isDirectory: true)
            try TestFixtures.copyDir("jamf-cli-data/\(kind)", to: folder)
            // Stamped as collect names a snapshot, so the summary builder sees it as current.
            let stamp = DateFormatter()
            stamp.dateFormat = "yyyyMMdd'T'HHmmss"
            stamp.locale = Locale(identifier: "en_US_POSIX")
            for file in try FileManager.default.contentsOfDirectory(atPath: folder.path)
            where file.hasSuffix(".json") {
                let url = folder.appendingPathComponent(file)
                let data = try Data(contentsOf: url)
                try FileManager.default.removeItem(at: url)
                try data.write(to: folder.appendingPathComponent(
                    "\(kind)_\(stamp.string(from: Date()))\(file == "\(kind).json" ? "" : "x").json"))
            }
        }
        let protect = dataDir.appendingPathComponent("protect-overview", isDirectory: true)
        try FileManager.default.createDirectory(at: protect, withIntermediateDirectories: true)
        try Data(#"[{"resource":"Computers","section":"Endpoints","value":"1"}]"#.utf8)
            .write(to: protect.appendingPathComponent("protect-overview.json"))
        return (try ConfigLoader.loadFromString(protectOnly), configURL, dataDir)
    }

    /// (a) The HTML report builds its Jamf Pro sections from the newest `overview`, `security`
    /// and the rest, whatever the workspace reports on.
    func testTheHTMLReportReadsNoJamfProSnapshotForAProtectOnlyWorkspace() async throws {
        let (_, _, dataDir) = try makeWorkspace()
        let alerts = dataDir.appendingPathComponent("protect-alerts", isDirectory: true)
        try FileManager.default.createDirectory(at: alerts, withIntermediateDirectories: true)
        try Data(#"[{"status":"New","severity":"High","computer":"mac-1","eventType":"e"}]"#.utf8)
            .write(to: alerts.appendingPathComponent("protect-alerts.json"))
        let config = try ConfigLoader.loadFromString(protectOnly + "protect:\n  enabled: true\n")
        let out = dataDir.deletingLastPathComponent().appendingPathComponent("report.html")
        try await ReportEngine.generateHTML(
            config: config, dataDir: dataDir, outputURL: out,
            workspace: try WorkspaceID(validating: ws), locateJamfCLI: { nil })
        let html = try String(contentsOf: out, encoding: .utf8)
        // The leftover security file's figures: its section anchor and the FileVault line.
        XCTAssertFalse(html.contains("security-controls"), "a security section is built from it")
        XCTAssertTrue(html.contains(#"id="protect-alerts""#), "the Protect sections are still built")
    }

    /// (c) The narrative's figures go to a model, so a Jamf Pro figure from the leftover
    /// snapshots must not be built for a Protect-only workspace.
    func testTheNarrativeBuildsNoJamfProFiguresForAProtectOnlyWorkspace() throws {
        let (_, configURL, dataDir) = try makeWorkspace()
        XCTAssertNil(ReportNarrative.input(configURL: configURL, dataDir: dataDir, workspace: ws))
    }

    /// (d) The day's summary feeds Historical Trends: a Protect-only day has no Jamf Pro line.
    func testTheDailySummaryOfAProtectOnlyWorkspaceHoldsNoJamfProFigure() async throws {
        let (config, _, dataDir) = try makeWorkspace()
        let out = dataDir.deletingLastPathComponent().appendingPathComponent("report.xlsx")
        try await ReportEngine(config: config, dataDir: dataDir, workspace: WorkspaceID(ws))
            .generate(outputURL: out, locateJamfCLI: { nil })
        // Collect's finalize writes a Protect-only day's summary; a report run writes none, so
        // the folder is absent or holds no summary of today.
        let dir = try WorkspacePaths.summariesDir(for: ws)
        let files = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        XCTAssertEqual(files.filter { $0.hasPrefix("summary_") }, [])
    }

    /// (e) The Cover and the manifest name a tenant URL read from the newest `overview`: a
    /// Protect-only workspace has no tenant, and a leftover file names a retired one.
    func testTheCoverNamesNoTenantFromALeftoverOverview() async throws {
        let (config, _, dataDir) = try makeWorkspace()
        try Data(#"[{"jamf_url":"https://retired.example.com"}]"#.utf8).write(
            to: dataDir.appendingPathComponent("overview/overview_20990101T000000.json"))
        let out = dataDir.deletingLastPathComponent().appendingPathComponent("report.xlsx")
        try await ReportEngine(config: config, dataDir: dataDir, workspace: WorkspaceID(ws))
            .generate(outputURL: out, locateJamfCLI: { nil })
        let cover = try XCTUnwrap(XLSXReader.tabs(of: out).first)
        XCTAssertFalse(
            cover.rows.flatMap { $0 }.map(\.description).joined().contains("retired.example.com"))
    }

    /// (g) The unmanaged switch and an earlier collect's site-limited verdict are both facts
    /// about Jamf Pro: a Protect-only workbook, run card and group report say neither.
    func testNoJamfProScopeNoteReachesAProtectOnlyReport() async throws {
        let (_, configURL, dataDir) = try makeWorkspace()
        try SiteScopeRecord(
            scope: .limited(computers: SiteScope.Seen(seen: 3, total: 9), mobileDevices: nil),
            collectedAt: Date(), profile: ws
        ).save(stateDir: dataDir.appendingPathComponent("state", isDirectory: true))
        let scoped = "devices:\n  exclude_unmanaged: true\nprotect:\n  enabled: true\n"

        func cells(_ yaml: String) async throws -> String {
            try yaml.write(to: configURL, atomically: true, encoding: .utf8)
            let out = dataDir.deletingLastPathComponent().appendingPathComponent("report.xlsx")
            try await ReportEngine(
                config: try ConfigLoader.loadFromString(yaml), dataDir: dataDir,
                workspace: WorkspaceID(ws)
            ).generate(outputURL: out, locateJamfCLI: { nil })
            return try XLSXReader.tabs(of: out).flatMap(\.rows).flatMap { $0 }
                .map(\.description).joined(separator: "\n")
        }

        let protect = try await cells(protectOnly + scoped)
        XCTAssertFalse(protect.contains("limited to some sites"), "the site-limit sentence")
        XCTAssertFalse(protect.contains("Unmanaged Devices"), "the Cover row")
        XCTAssertFalse(protect.lowercased().contains("whole fleet"), "a Protect tab's note")
        XCTAssertNil(SiteScope.persisted(profile: ws).summary, "the run card's Scope fact")
        XCTAssertEqual(FleetReportEmitter.siteScopeNotes(profiles: [ws]), [])
        XCTAssertEqual(ConfigDoctorService.siteScopeRows(profile: ws), [], "Config Doctor's row")

        // The same files are read for a Jamf Pro workspace, so the absences are the gate.
        let jamfPro = try await cells(scoped)
        XCTAssertTrue(jamfPro.contains("limited to some sites"))
        XCTAssertTrue(jamfPro.contains("Unmanaged Devices"))
        XCTAssertNotNil(SiteScope.persisted(profile: ws).summary)
        XCTAssertFalse(ConfigDoctorService.siteScopeRows(profile: ws).isEmpty)
    }

    /// The group reports: the workspace keeps a row with no Mac count, and its old Jamf Pro day
    /// adds nothing to the group's figures.
    func testTheGroupReportsTakeNoJamfProFigureFromAProtectOnlyWorkspace() throws {
        let (_, _, dataDir) = try makeWorkspace()
        let out = dataDir.deletingLastPathComponent()
        func day(_ date: String, _ devices: Int) -> DailySummary {
            DailySummary(
                date: date, totalDevices: devices, fileVaultPct: nil, compliancePct: nil,
                staleCount: nil, osCurrentPct: nil, crowdstrikePct: nil, patchPct: nil)
        }
        let days = [
            "pro": [day("2026-11-01", 90), day("2026-12-01", 100)],
            ws: [day("2026-11-01", 7), day("2026-12-01", 0)],
        ]
        let group = ReportGroup(name: "g", workspaces: ["pro", ws])
        let csv = try XCTUnwrap(FleetReportEmitter.emit(
            group: group, lookbackDays: 7, timestamp: "t", outputDir: out,
            summariesFor: { days[$0] ?? [] }))
        let macs = try String(contentsOf: csv, encoding: .utf8)
            .split(separator: "\n").first { $0.hasPrefix("Macs,") }
        XCTAssertEqual(macs?.hasPrefix("Macs,100,90,"), true, "\(macs ?? "no Macs line")")
        let xlsx = try XCTUnwrap(FleetWorkbookEmitter.emit(
            group: group, lookbackDays: 7, timestamp: "t", outputDir: out,
            summariesFor: { days[$0] ?? [] }))
        let row = try XLSXReader.tabs(of: xlsx).flatMap(\.rows)
            .first { $0.first?.description == XLSXReader.Cell.text(ws).description && $0.count > 1 }
        XCTAssertEqual(
            row?[1].description, XLSXReader.Cell.text("\u{2014}").description,
            "no Mac count, not 0")
    }

    /// (f) The inventory CSV reads the leftover `computers` and `ea-results` snapshots.
    func testTheInventoryCSVIsRefusedForAProtectOnlyWorkspace() async throws {
        let (_, _, dataDir) = try makeWorkspace()
        let out = dataDir.deletingLastPathComponent().appendingPathComponent("inventory.csv")
        do {
            try await ReportEngine.inventoryCSV(
                profile: ws, workspacePaths: WorkspacePaths.self, outputURL: out)
            XCTFail("an inventory was built from leftover Jamf Pro snapshots")
        } catch ReportEngineError.noJamfPro {
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: out.path))
    }

    /// A shared workspace whose `profiles.protect` the file now holds but this Mac pinned as
    /// another value: unconfirmed, so every gate leaves it as a Jamf Pro workspace.
    private func makeUnconfirmedWorkspace() throws -> (config: ReportConfig, configURL: URL, dataDir: URL) {
        let made = try makeWorkspace(shared: true)
        try "shared_workspace:\n  enabled: true\nprofiles:\n  protect: pinned-other\n".write(
            to: made.configURL, atomically: true, encoding: .utf8)
        _ = SharedConfigPin.check(profile: ws, appSupport: AppSupport.directory())
        try ("shared_workspace:\n  enabled: true\n" + protectOnly).write(
            to: made.configURL, atomically: true, encoding: .utf8)
        return (try ConfigLoader.load(from: made.configURL), made.configURL, made.dataDir)
    }

    /// The Generate sheet and the engine ask one question, so they cannot disagree.
    func testTheSheetAndTheEngineAgreeOnWhichWorkspaceIsProtectOnly() throws {
        _ = try makeWorkspace()
        XCTAssertTrue(EnvironmentProfiles.isConfirmedProtectOnlyReport(workspace: ws))
        let (config, _, _) = try makeUnconfirmedWorkspace()
        XCTAssertFalse(EnvironmentProfiles.isConfirmedProtectOnlyReport(workspace: ws))
        XCTAssertFalse(EnvironmentProfiles.isConfirmedProtectOnlyReport(config: config, workspace: ws))
        let state = GenerateSheetState()
        state.noJamfPro = true
        state.protectOnlyWorkbook = EnvironmentProfiles.isConfirmedProtectOnlyReport(workspace: ws)
        XCTAssertTrue(state.offeredTypes.contains(.csv), "the full workbook, so the full choices")
        XCTAssertEqual(state.offeredSheetGroups.flatMap(\.sheets).count,
                       CustomSheetGroup.allGroups.flatMap(\.sheets).count)
    }

    /// An unconfirmed workspace is a Jamf Pro workspace to every reader: HTML, summary and
    /// narrative still build from its Jamf Pro snapshots.
    func testAnUnconfirmedProtectOnlyWorkspaceKeepsTheHTMLTheSummaryAndTheNarrative() async throws {
        let (config, configURL, dataDir) = try makeUnconfirmedWorkspace()
        let out = dataDir.deletingLastPathComponent().appendingPathComponent("report.html")
        try await ReportEngine.generateHTML(
            config: config, dataDir: dataDir, outputURL: out,
            workspace: try WorkspaceID(validating: ws), locateJamfCLI: { nil })
        XCTAssertTrue(try String(contentsOf: out, encoding: .utf8).contains("security-controls"))
        XCTAssertNotNil(ReportNarrative.input(configURL: configURL, dataDir: dataDir, workspace: ws))
        let xlsx = dataDir.deletingLastPathComponent().appendingPathComponent("report.xlsx")
        try await ReportEngine(config: config, dataDir: dataDir, workspace: WorkspaceID(ws))
            .generate(outputURL: xlsx, locateJamfCLI: { nil })
        let files = try FileManager.default.contentsOfDirectory(
            atPath: try WorkspacePaths.summariesDir(for: ws).path)
        XCTAssertFalse(files.filter { $0.hasPrefix("summary_") }.isEmpty, "today's summary is written")
    }

    /// A local, unpinned workspace whose block names another workspace's login is refused: it
    /// confirms nothing for any caller, and the config read keeps the refusal rather than naming
    /// a Jamf Pro login, which would lift it.
    func testARefusedBlockConfirmsNothingAndStaysRefused() throws {
        let (_, configURL, _) = try makeWorkspace()
        try "profiles:\n  protect: other\n".write(to: configURL, atomically: true, encoding: .utf8)
        let environment = EnvironmentProfiles.read(workspace: ws)
        XCTAssertNotNil(environment.refusal(workspace: ws))
        XCTAssertFalse(environment.isConfirmedProtectOnly(workspace: ws), "a refused block")
        let read = WorkspaceConfigRead.readEnvironment(profile: ws).profiles
        XCTAssertNotNil(read.refusal(workspace: ws), "the config read lifted the refusal")
    }

    /// The folder name of a profile holding a colon is percent-encoded. The gate must ask under
    /// the profile name: under the folder's, the block names another workspace, is refused, and
    /// the narrative would be built from leftover figures.
    func testTheNarrativeGateUsesTheProfileNameNotItsEncodedFolder() throws {
        let name = "po:1"
        let (_, configURL, dataDir) = try makeWorkspace(name: name)
        try "profiles:\n  protect: \"po:1\"\n".write(
            to: configURL, atomically: true, encoding: .utf8)
        XCTAssertNotEqual(configURL.deletingLastPathComponent().lastPathComponent, name)
        XCTAssertTrue(EnvironmentProfiles.isConfirmedProtectOnlyReport(workspace: name))
        XCTAssertNil(
            ReportNarrative.input(configURL: configURL, dataDir: dataDir, workspace: name))
    }

    /// The newest daily summary can be a Jamf Pro day written before the workspace dropped Jamf
    /// Pro: its device count and stale figure are not a Protect report's, and the Needs attention
    /// sentences and the Macs fact read the newest one. The PDF builds the same inputs and
    /// sections as the HTML report.
    func testAJamfProEraSummaryIsNotReadForAProtectOnlyReport() throws {
        let (config, _, dataDir) = try makeWorkspace()
        let dir = try WorkspacePaths.summariesDir(for: ws)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let day = String(ISO8601DateFormatter().string(from: Date()).prefix(10))
        try JSONSerialization.data(withJSONObject: [
            "date": day, "totalDevices": 4321, "source": "jamf-cli", "staleCount": 77,
        ]).write(to: dir.appendingPathComponent("summary_\(day).json"))
        var report = HtmlReport(config: config, dataDir: dataDir)
        report.workspace = try WorkspaceID(validating: ws)
        let inputs = report.loadInputs(for: Set(SectionID.allCases))
        XCTAssertTrue(inputs.summaries.isEmpty, "the Jamf Pro day was read")
        XCTAssertTrue(inputs.sources.isEmpty, "no Jamf Pro snapshot is listed as a source")
        // The same folder is readable by a Jamf Pro workspace, so the empty result is the gate.
        var jamfPro = HtmlReport(config: try ConfigLoader.loadFromString(""), dataDir: dataDir)
        jamfPro.workspace = try WorkspaceID(validating: ws)
        XCTAssertEqual(jamfPro.loadInputs(for: Set(SectionID.allCases)).summaries.count, 1)
        let kept = ReportEngine.htmlSections(
            of: FullInstanceTemplate(), config: config, workspace: try WorkspaceID(validating: ws))
        XCTAssertFalse(kept.contains(.securityTiles) || kept.isEmpty, "\(kept)")
    }

    /// (g) The period report reads the daily summaries and the `ea-results` snapshots, which a
    /// Protect-only workspace holds only from before it dropped Jamf Pro.
    func testThePeriodReportIsRefusedForAProtectOnlyWorkspace() throws {
        let (_, configURL, _) = try makeWorkspace()
        let summaries = try WorkspacePaths.summariesDir(for: ws)
        try FileManager.default.createDirectory(at: summaries, withIntermediateDirectories: true)
        try Data(#"{"date":"2026-04-01","totalDevices":9,"fileVaultPct":50,"source":"test"}"#.utf8)
            .write(to: summaries.appendingPathComponent("summary_2026-04-01.json"))
        let kind = ReportPeriod.Kind.explicit(start: Date(timeIntervalSince1970: 0), end: Date())

        XCTAssertTrue(PeriodReportService.catalog(profile: ws).isEmpty)
        XCTAssertNil(PeriodReportService.resolvedPeriod(profile: ws, kind: kind))
        XCTAssertThrowsError(try PeriodReportService.generate(
            profile: ws, kind: kind, metricIDs: [])) { error in
            XCTAssertEqual(error as? PeriodReportService.ServiceError, .noJamfPro)
        }

        // The same files in a Jamf Pro workspace are a period's figures.
        try "".write(to: configURL, atomically: true, encoding: .utf8)
        XCTAssertFalse(PeriodReportService.catalog(profile: ws).isEmpty)
        XCTAssertNotNil(PeriodReportService.resolvedPeriod(profile: ws, kind: kind))
    }
}
