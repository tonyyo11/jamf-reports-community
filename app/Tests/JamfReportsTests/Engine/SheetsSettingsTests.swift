import Foundation
import XCTest
import ZIPFoundation
@testable import JamfReports

/// `sheets.only`, `skip` and `order` decide the tabs of every workbook the app writes: the
/// jamf-cli tabs, the CSV tabs and the Jamf School tabs, after the template chose its sheets.
final class SheetsSettingsTests: XCTestCase {

    // MARK: - Generated workbooks

    func testSkipRemovesAJamfCLITabFromTheWorkbookGenerateWrites() async throws {
        try await withScratch { scratch in
            let dataDir = try fixtureData(["overview"], in: scratch)
            let plain = try await generate(ReportConfig(), dataDir: dataDir, in: scratch)
            XCTAssertTrue(plain.contains("Fleet Overview"), "the fixture writes the tab: \(plain)")

            let skipped = try await generate(
                try ConfigLoader.loadFromString("sheets:\n  skip: [fleet overview]\n"),
                dataDir: dataDir, in: scratch)
            XCTAssertFalse(skipped.contains("Fleet Overview"), "\(skipped)")
            XCTAssertTrue(skipped.contains("Cover"))
        }
    }

    func testOrderMovesAnEATabAheadOfTheJamfCLITabs() async throws {
        try await withScratch { scratch in
            let dataDir = try fixtureData([], in: scratch)
            let eaDir = dataDir.appendingPathComponent("ea-results", isDirectory: true)
            try FileManager.default.createDirectory(at: eaDir, withIntermediateDirectories: true)
            try JSONSerialization.data(withJSONObject: [
                ["definition_id": "1", "device": "Mac-1", "ea_name": "FV", "value": "Encrypted"],
            ]).write(to: eaDir.appendingPathComponent("ea-results_20261004T100000.json"))
            let config = try ConfigLoader.loadFromString("""
            custom_eas:
              - {name: FileVault, column: FV, type: boolean, true_value: Encrypted}
            sheets:
              order: ["FileVault", "Cover"]
            """)
            let tabs = try await generate(config, dataDir: dataDir, in: scratch)
            XCTAssertEqual(Array(tabs.prefix(2)), ["FileVault", "Cover"], "\(tabs)")
        }
    }

    func testOnlyAndTheCustomTemplatesSelectionBothApply() async throws {
        try await withScratch { scratch in
            let config = try ConfigLoader.loadFromString(
                "sheets:\n  only: [Cover, Fleet Overview, Security Posture]\n")
            let template = CustomTemplate(
                includedSheets: [.cover, .compliancePosture, .fleetOverview])
            let tabs = try await generate(
                config, dataDir: try fixtureData(["overview", "security"], in: scratch),
                in: scratch, template: template)
            XCTAssertEqual(tabs, ["Cover", "Fleet Overview"],
                           "Security Posture is not in the template, Compliance Posture not "
                               + "in only")
        }
    }

    func testTheJamfSchoolWorkbookHonoursSkipAndOrder() async throws {
        try await withScratch { scratch in
            let dataDir = try fixtureData([], in: scratch)
            try SchoolRows.write([], kind: "school-ibeacons", into: dataDir)
            try SchoolRows.write([SchoolRows.row("school-dep-devices")],
                                 kind: "school-dep-devices", into: dataDir)
            let lines = Lines()
            func school(_ yaml: String) async throws -> [String] {
                let out = scratch.appendingPathComponent("school-\(UUID().uuidString).xlsx")
                try await ReportEngine.schoolGenerate(
                    config: try ConfigLoader.loadFromString(yaml),
                    dataDir: dataDir, outputURL: out, onLine: { lines.add($0.text) })
                return try Self.tabs(of: out)
            }
            let plain = try await school("sheets:\n  order: []\n")
            let ordered = try await school("sheets:\n  order: [ibeacons]\n")
            let skipped = try await school("sheets:\n  skip: [IBEACONS]\n")
            XCTAssertEqual(plain, ["DEP Devices", "iBeacons"])
            XCTAssertEqual(ordered, ["iBeacons", "DEP Devices"])
            XCTAssertEqual(skipped, ["DEP Devices"])
            XCTAssertEqual(lines.warnings, [])
            let ignored = try await school("sheets:\n  only: [Fleet Overview]\n")
            XCTAssertEqual(ignored, plain, "a Jamf Pro tab is no tab of a School workbook")
            XCTAssertEqual(lines.warnings, [
                "[warn] sheets.only names no tab of this workbook (\"Fleet Overview\"), so the "
                    + "app ignores it.",
            ])
        }
    }

    // MARK: - An only list that names no tab

    func testAnOnlyListThatNamesNoJamfCLITabIsIgnoredWithAWarning() async throws {
        try await withScratch { scratch in
            let dataDir = try fixtureData(["overview"], in: scratch)
            let plain = try await generate(ReportConfig(), dataDir: dataDir, in: scratch)
            // A typo, and a tab no writer has: neither is a tab of this workbook.
            for typed in ["[Fleet Overveiw, Cover Page]", "[Device Inventory]"] {
                let lines = Lines()
                let tabs = try await generate(
                    try ConfigLoader.loadFromString("sheets:\n  only: \(typed)\n"),
                    dataDir: dataDir, in: scratch, lines: lines)
                XCTAssertEqual(tabs, plain, typed)
                XCTAssertEqual(lines.warnings.count, 1, "\(typed): \(lines.warnings)")
            }
        }
    }

    func testAnOnlyListWithOneMatchKeepsOnlyTheMatch() async throws {
        try await withScratch { scratch in
            let lines = Lines()
            let tabs = try await generate(
                try ConfigLoader.loadFromString("sheets:\n  only: [cover, Covr]\n"),
                dataDir: try fixtureData(["overview"], in: scratch), in: scratch, lines: lines)
            XCTAssertEqual(tabs, ["Cover"])
            XCTAssertEqual(lines.warnings, [])
        }
    }

    // MARK: - A Protect-only workspace

    private static let protectOnly = "profiles:\n  protect: po\n"

    /// A Protect-only workspace's snapshots: its Protect Overview, and a Jamf Pro overview left
    /// from before it dropped Jamf Pro, which no tab may show.
    private func protectOnlyData(in scratch: URL) throws -> URL {
        let dataDir = try fixtureData(["overview"], in: scratch)
        try addProtectOverview(to: dataDir)
        return dataDir
    }

    private func addProtectOverview(to dataDir: URL) throws {
        let folder = dataDir.appendingPathComponent("protect-overview", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(#"[{"resource":"Computers","section":"Endpoints","value":"1"}]"#.utf8)
            .write(to: folder.appendingPathComponent("protect-overview.json"))
    }

    func testAConfirmedProtectOnlyWorkbookHoldsTheCoverAndTheProtectTabsOnly() async throws {
        try await withScratch { scratch in
            let lines = Lines()
            let out = scratch.appendingPathComponent("out-\(UUID().uuidString)/report.xlsx")
            try await ReportEngine(
                config: try ConfigLoader.loadFromString(Self.protectOnly),
                dataDir: try protectOnlyData(in: scratch), workspace: WorkspaceID("po"))
                .generate(outputURL: out, locateJamfCLI: { nil }, onLine: { lines.add($0.text) })
            let tabs = try XLSXReader.tabs(of: out)
            XCTAssertEqual(tabs.map(\.name), ["Cover", "Protect Overview"])
            let cover = try XCTUnwrap(tabs.first).rows.flatMap { $0 }.map(\.description)
                .joined(separator: " ")
            XCTAssertFalse(cover.contains("Enrolled Devices"), "no Fleet Overview to point to")
            XCTAssertFalse(cover.contains("Fleet Overview"), "the manifest lists only real tabs")
            XCTAssertTrue(cover.contains("Protect Overview"))
            XCTAssertEqual(lines.all.filter { $0.contains("no writer") }, [])
        }
    }

    /// A block that names another profile is refused: nothing runs for it, so it confirms no
    /// Protect-only workspace either. The report keeps every tab and names the refusal.
    func testARefusedProtectBlockKeepsTheFullWorkbookAndNamesTheRefusal() async throws {
        try await withScratch { scratch in
            let lines = Lines()
            let out = scratch.appendingPathComponent("out-\(UUID().uuidString)/report.xlsx")
            try await ReportEngine(
                config: try ConfigLoader.loadFromString("profiles:\n  protect: other\n"),
                dataDir: try protectOnlyData(in: scratch), workspace: WorkspaceID("po"))
                .generate(outputURL: out, locateJamfCLI: { nil }, onLine: { lines.add($0.text) })
            XCTAssertTrue(try Self.tabs(of: out).contains("Fleet Overview"))
            XCTAssertTrue(
                lines.all.contains {
                    $0.hasPrefix("[warn]") && $0.contains("profiles.protect names 'other'")
                },
                "\(lines.all)")
        }
    }

    /// A computers file that holds `null`, left in a workspace's data folder.
    private func writeDamagedComputers(in dataDir: URL) throws {
        let folder = dataDir.appendingPathComponent("computers", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("null".utf8).write(to: folder.appendingPathComponent("computers_20261201T060000.json"))
    }

    /// No tab of a Protect-only workbook reads the computers list, so a damaged one left from the
    /// Jamf Pro days is not this run's failure and the run does not end partial.
    func testADamagedLeftoverComputersFileDoesNotFailAProtectOnlyRun() async throws {
        try await withScratch { scratch in
            let dataDir = try protectOnlyData(in: scratch)
            try writeDamagedComputers(in: dataDir)
            let out = scratch.appendingPathComponent("out-\(UUID().uuidString)/report.xlsx")
            let failures = try await ReportEngine(
                config: try ConfigLoader.loadFromString(Self.protectOnly),
                dataDir: dataDir, workspace: WorkspaceID("po"))
                .generate(outputURL: out, locateJamfCLI: { nil })
            XCTAssertEqual(failures.map(\.sheet), [])
        }
    }

    /// The twin: the same file in a Jamf Pro workspace still ends the run partial, so the guard
    /// cannot be widened past a confirmed Protect-only workspace. No Executive tab reads the
    /// computers list, so only the run's own check can name the file.
    func testTheSameDamagedComputersFileStillFailsAJamfProRun() async throws {
        try await withScratch { scratch in
            let dataDir = try fixtureData(["overview"], in: scratch)
            try writeDamagedComputers(in: dataDir)
            let out = scratch.appendingPathComponent("out-\(UUID().uuidString)/report.xlsx")
            let failures = try await ReportEngine(
                config: try ConfigLoader.loadFromString(""),
                dataDir: dataDir, workspace: WorkspaceID("jp"))
                .generate(outputURL: out, template: ExecutiveTemplate(), locateJamfCLI: { nil })
            XCTAssertEqual(failures.map(\.sheet), ["Computers snapshot"])
        }
    }

    /// The Mac pinned `profiles.protect: a` for this shared workspace; the file now says `po`, which
    /// this Mac has not confirmed, so the workspace keeps the full workbook.
    func testAnUnconfirmedProtectOnlyWorkspaceKeepsTheFullWorkbook() async throws {
        try await withScratch { scratch in
            let root = scratch.appendingPathComponent("ws-root", isDirectory: true)
            let workspace = root.appendingPathComponent("po", isDirectory: true)
            try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
            try "shared_workspace:\n  enabled: true\nprofiles:\n  protect: a\n".write(
                to: workspace.appendingPathComponent("config.yaml"), atomically: true,
                encoding: .utf8)
            setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
            defer { unsetenv("JRC_TEST_WORKSPACES_ROOT") }
            _ = SharedConfigPin.check(profile: "po", appSupport: AppSupport.directory())
            let out = scratch.appendingPathComponent("out-\(UUID().uuidString)/report.xlsx")
            try await ReportEngine(
                config: try ConfigLoader.loadFromString(Self.protectOnly),
                dataDir: try protectOnlyData(in: scratch), workspace: WorkspaceID("po"))
                .generate(outputURL: out, locateJamfCLI: { nil })
            XCTAssertTrue(try Self.tabs(of: out).contains("Fleet Overview"))
        }
    }

    func testAProtectOnlyWorkbookHasNoChartsTab() async throws {
        try await withScratch { scratch in
            let dataDir = try chartData(in: scratch, profile: "po")
            try addProtectOverview(to: dataDir)
            let charts = "charts: {enabled: true, save_png: false}\n"
            _ = SharedConfigPin.check(profile: "po", appSupport: AppSupport.directory())
            func tabs(_ yaml: String) async throws -> [String] {
                let out = scratch.appendingPathComponent("out-\(UUID().uuidString)/report.xlsx")
                try await ReportEngine(
                    config: try ConfigLoader.loadFromString(yaml), dataDir: dataDir,
                    workspace: WorkspaceID("po")
                ).generate(outputURL: out, locateJamfCLI: { nil })
                return try Self.tabs(of: out)
            }
            let jamfPro = try await tabs(charts)
            XCTAssertTrue(jamfPro.contains("Charts"), "control: this history makes a Charts tab")
            let protect = try await tabs(Self.protectOnly + charts)
            XCTAssertEqual(
                protect, ["Cover", "Protect Overview"], "the summaries are Jamf Pro figures")
        }
    }

    func testAnOnlyListNamingAJamfProTabIsIgnoredOnAProtectOnlyWorkbook() async throws {
        try await withScratch { scratch in
            let lines = Lines()
            let out = scratch.appendingPathComponent("out-\(UUID().uuidString)/report.xlsx")
            try await ReportEngine(
                config: try ConfigLoader.loadFromString(
                    Self.protectOnly + "sheets:\n  only: [Fleet Overview]\n"),
                dataDir: try protectOnlyData(in: scratch), workspace: WorkspaceID("po"))
                .generate(outputURL: out, locateJamfCLI: { nil }, onLine: { lines.add($0.text) })
            XCTAssertEqual(try Self.tabs(of: out), ["Cover", "Protect Overview"])
            XCTAssertEqual(lines.warnings, [
                "[warn] sheets.only names no tab of this workbook (\"Fleet Overview\"), so the "
                    + "app ignores it.",
            ])
        }
    }

    // MARK: - The Charts tab

    func testAChartsTabTheListsDropIsNotRenderedUnlessItsPNGsAreSaved() async throws {
        try await withScratch { scratch in
            let dataDir = try chartData(in: scratch)
            let shown = try await chartRun(scratch, dataDir, savePNG: false, sheets: "{}")
            XCTAssertTrue(shown.tabs.contains("Charts"), "the summaries make a Charts tab")
            XCTAssertEqual(shown.pngs, 0)
            let saved = try await chartRun(scratch, dataDir, savePNG: true,
                                           sheets: "{skip: [charts]}")
            XCTAssertFalse(saved.tabs.contains("Charts"))
            XCTAssertGreaterThan(saved.pngs, 0, "save_png still writes the PNGs")
            let neither = try await chartRun(scratch, dataDir, savePNG: false,
                                             sheets: "{skip: [charts]}")
            XCTAssertFalse(neither.tabs.contains("Charts"))
            XCTAssertEqual(neither.pngs, 0)
        }
    }

    func testOnlyChartsWritesTheChartsTabWhenNoJamfCLISheetHasData() async throws {
        try await withScratch { scratch in
            let dataDir = try chartData(in: scratch)
            for sheets in ["{only: [Charts]}", "{only: [Charts, Fleet Overview]}"] {
                let run = try await chartRun(scratch, dataDir, savePNG: false, sheets: sheets)
                XCTAssertEqual(run.tabs, ["Charts"], sheets)
            }
            // Nothing to write is still "no cached data": no summaries for this profile, or a
            // Charts tab the lists then drop.
            for (profile, sheets) in [("empty", "{only: [Charts]}"),
                                      ("charts", "{only: [Fleet Overview]}")] {
                do {
                    _ = try await chartRun(scratch, dataDir, savePNG: true, sheets: sheets,
                                           profile: profile)
                    XCTFail("\(profile) \(sheets): expected noCachedData")
                } catch ReportEngineError.noCachedData {}
            }
        }
    }

    func testChartPNGsReachAnOutputFolderThatDoesNotExistYet() async throws {
        try await withScratch { scratch in
            let run = try await chartRun(scratch, try chartData(in: scratch), savePNG: true,
                                         sheets: "{}")
            XCTAssertGreaterThan(run.pngs, 0)
        }
    }

    /// An empty data folder, with the summary fixtures as profile `charts`'s trend history.
    private func chartData(in scratch: URL, profile: String = "charts") throws -> URL {
        try TestFixtures.copyDir(
            "snapshots/computers/summaries",
            to: scratch.appendingPathComponent("\(profile)/snapshots/summaries"))
        let dataDir = try fixtureData([], in: scratch)
        try TestFixtures.saveEmptyList(in: dataDir)
        return dataDir
    }

    /// generate into a folder that does not exist yet; the tabs and the PNGs beside it.
    private func chartRun(
        _ scratch: URL, _ dataDir: URL, savePNG: Bool, sheets: String,
        profile: String = "charts"
    ) async throws -> (tabs: [String], pngs: Int) {
        let out = scratch.appendingPathComponent("out-\(UUID().uuidString)/report.xlsx")
        let config = try ConfigLoader.loadFromString("""
        charts: {enabled: true, save_png: \(savePNG)}
        sheets: \(sheets)
        """)
        try await ReportEngine(config: config, dataDir: dataDir, workspace: WorkspaceID(profile))
            .generate(outputURL: out, locateJamfCLI: { nil })
        let folder = try FileManager.default.contentsOfDirectory(
            atPath: out.deletingLastPathComponent().path)
        return (try Self.tabs(of: out), folder.filter { $0.hasSuffix(".png") }.count)
    }

    func testKeepsSaysWhetherTheListsKeepATab() {
        XCTAssertTrue(SheetsConfig().keeps("Charts"))
        XCTAssertFalse(SheetsConfig(only: nil, skip: ["CHARTS"], order: nil).keeps("Charts"))
        XCTAssertFalse(SheetsConfig(only: ["Cover"], skip: nil, order: nil).keeps("Charts"))
        XCTAssertTrue(SheetsConfig(only: ["Cover", "charts"], skip: nil, order: ["Cover"])
            .keeps("Charts"))
    }

    // MARK: - The pieces

    func testASheetSkipLeavesOutNeverRunsSoItCannotFailTheRun() {
        struct Broken: Error {}
        var ran = false
        let registry = SheetRegistry(plan: [
            (SheetID.cover.rawValue, { ran = true; throw Broken() }),
            (SheetID.fleetOverview.rawValue, {}),
        ])
        let (written, failures, _) = registry.writeSelected(
            template: CustomTemplate(includedSheets: [.cover, .fleetOverview]),
            sheets: SheetsConfig(only: nil, skip: ["COVER"], order: nil))
        XCTAssertEqual(written, ["Fleet Overview"])
        XCTAssertTrue(failures.isEmpty)
        XCTAssertFalse(ran)
    }

    func testArrangeMatchesTabNamesTheWayTheWorkbookWritesThem() {
        let longName = "Endpoint Detection Agent Status Long Name"
        let workbook = Workbook()
        for name in ["Cover", ReportEngine.chartsSheetName, longName, "Fleet Overview"] {
            workbook.addSheet(name)
        }
        workbook.arrange(by: SheetsConfig(only: nil, skip: ["charts"], order: [longName]))
        XCTAssertNil(workbook.sheet(named: "Charts"), "the Charts tab follows skip too")
        let out = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-arrange-\(UUID().uuidString).xlsx")
        defer { try? FileManager.default.removeItem(at: out) }
        XCTAssertNoThrow(try workbook.write(to: out))
        XCTAssertEqual(try Self.tabs(of: out),
                       [String(longName.prefix(31)), "Cover", "Fleet Overview"])
    }

    // MARK: - Helpers

    /// Tab names in workbook order, from `xl/workbook.xml`.
    static func tabs(of xlsx: URL) throws -> [String] {
        let archive = try Archive(url: xlsx, accessMode: .read)
        let entry = try XCTUnwrap(archive["xl/workbook.xml"])
        var data = Data()
        _ = try archive.extract(entry) { data.append($0) }
        let xml = String(decoding: data, as: UTF8.self)
        return xml.matches(of: #/<sheet name="([^"]*)"/#).map { String($0.output.1) }
    }

    private func generate(
        _ config: ReportConfig, dataDir: URL, in scratch: URL,
        template: any ReportTemplate = FullInstanceTemplate(), lines: Lines = Lines()
    ) async throws -> [String] {
        let out = scratch.appendingPathComponent("out-\(UUID().uuidString)/report.xlsx")
        try await ReportEngine(config: config, dataDir: dataDir)
            .generate(outputURL: out, template: template, locateJamfCLI: { nil },
                      onLine: { lines.add($0.text) })
        return try Self.tabs(of: out)
    }

    /// The `sheets` warnings a run logged.
    final class Lines: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [String] = []
        func add(_ line: String) { lock.lock(); stored.append(line); lock.unlock() }
        var all: [String] { lock.lock(); defer { lock.unlock() }; return stored }
        var warnings: [String] {
            lock.lock(); defer { lock.unlock() }
            return stored.filter { $0.hasPrefix("[warn] sheets.") }
        }
    }

    private func fixtureData(_ kinds: [String], in scratch: URL) throws -> URL {
        let dataDir = scratch.appendingPathComponent("jamf-cli-data", isDirectory: true)
        try FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true)
        for kind in kinds {
            try TestFixtures.copyDir("jamf-cli-data/\(kind)",
                                     to: dataDir.appendingPathComponent(kind, isDirectory: true))
        }
        return dataDir
    }

    /// A scratch folder that is also the workspaces root, so nothing generate writes beside the
    /// workbook (summaries, archives) can reach a real workspace.
    private func withScratch(_ body: (URL) async throws -> Void) async throws {
        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-sheets-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        let saved = ProcessInfo.processInfo.environment["JRC_TEST_WORKSPACES_ROOT"]
        setenv("JRC_TEST_WORKSPACES_ROOT", scratch.path, 1)
        defer {
            if let saved { setenv("JRC_TEST_WORKSPACES_ROOT", saved, 1) }
            else { unsetenv("JRC_TEST_WORKSPACES_ROOT") }
            try? FileManager.default.removeItem(at: scratch)
        }
        try await body(scratch)
    }
}
