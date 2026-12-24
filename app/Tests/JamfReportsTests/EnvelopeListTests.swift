import XCTest
@testable import JamfReports

/// A list can be saved bare or in an envelope (`{"totalCount": 2, "results": [...]}`). Every reader
/// takes both (`Data.unwrappingResults`): one that takes the bare list alone would report a kind
/// missing, or not read, that another reader of the same file used.
final class EnvelopeListTests: XCTestCase {

    /// Written by the app from its own encoder, never in an envelope.
    private static let appWritten: Set = [
        "patch-device-failures", "update-device-failures", "patch-release-dates",
    ]
    private static let folders = ["computers-v4": "computers"]
    private let now = Date.testNoon

    private func inEnvelope(_ list: Data) throws -> Data {
        guard let rows = try JSONSerialization.jsonObject(
            with: list, options: .fragmentsAllowed) as? [Any] else { return list }
        return try JSONSerialization.data(
            withJSONObject: ["totalCount": rows.count, "results": rows])
    }

    /// One file of each committed fixture kind, as saved or with each list in its envelope.
    private func stage(enveloped: Bool, at place: URL? = nil) throws -> URL {
        let files = FileManager.default
        let dir = place ?? files.temporaryDirectory
            .appendingPathComponent("jrc-envelope-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/jamf-cli-data", isDirectory: true)
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyyMMdd'T'HHmmss"
        let stamp = format.string(from: now.addingTimeInterval(-3_600))
        for kind in try files.contentsOfDirectory(atPath: fixtures.path).sorted() {
            let source = fixtures.appendingPathComponent(kind, isDirectory: true)
            let names = try files.contentsOfDirectory(atPath: source.path)
                .filter { $0.hasSuffix(".json") }.sorted()
            // The largest: some kinds also hold an empty answer.
            let texts = try names.map { try Data(contentsOf: source.appendingPathComponent($0)) }
            guard let bytes = texts.max(by: { $0.count < $1.count }) else { continue }
            let name = Self.folders[kind] ?? kind
            let folder = dir.appendingPathComponent(name, isDirectory: true)
            try files.createDirectory(at: folder, withIntermediateDirectories: true)
            try (enveloped && !Self.appWritten.contains(kind) ? inEnvelope(bytes) : bytes)
                .write(to: folder.appendingPathComponent("\(name)_\(stamp).json"))
        }
        return dir
    }

    /// Every workbook tab's cells, or why it was not written.
    private func tabs(_ dataDir: URL) throws -> [String: [String]] {
        BoundedFile.resetSizeRefusals()
        defer { BoundedFile.resetSizeRefusals() }
        var found: [String: [String]] = [:]
        let workbook = Workbook()
        let core = CoreDashboard(
            config: try ConfigLoader.loadFromString(""), dataDir: dataDir, workbook: workbook,
            now: now)
        for (name, write) in core.sheetPlan {
            do { try write() } catch { found[name] = ["threw \(type(of: error))"] }
        }
        for sheet in workbook.worksheets {
            found[sheet.name, default: []] += sheet.cells.map {
                "\($0.row),\($0.col) \($0.value)"
            }
        }
        found["not read"] = BoundedFile.allOtherRefusals.map(\.kind).sorted()
        return found
    }

    func testEveryWorkbookTabReadsAListInItsEnvelopeAsTheBareList() throws {
        let bare = try tabs(stage(enveloped: false))
        let enveloped = try tabs(stage(enveloped: true))
        XCTAssertGreaterThan(
            bare.values.filter { ($0.first ?? "threw").hasPrefix("threw") == false }.count, 20,
            "the fixtures fill most tabs, or this compares nothing")
        XCTAssertEqual(bare["not read"], [])
        for name in Set(bare.keys).union(enveloped.keys).sorted() {
            let (a, b) = (bare[name] ?? [], enveloped[name] ?? [])
            let first = zip(a, b).first { $0 != $1 }.map { "\($0)" }
            XCTAssertTrue(a == b, "\(name): \(first ?? "\(a.count) cells, then \(b.count)")")
        }
    }

    /// The day's summary, the score's inputs and the HTML report's own list reader.
    func testTheSummaryTheScoreAndTheHTMLReadAListInItsEnvelope() throws {
        func figures(_ dataDir: URL) throws -> [String: String] {
            let config = try ConfigLoader.loadFromString("")
            let summaries = dataDir.appendingPathComponent("summaries", isDirectory: true)
            ReportEngine(config: config, dataDir: dataDir)
                .emitSummaryJSON(summariesDir: summaries, day: now)
            let day = try XCTUnwrap(SummaryJSONParser.parseDirectory(summaries).first)
            let sources = SecurityScoreInputs.load(
                dataDir: dataDir, factors: config.resolvedScoreFactors, computerDates: nil)
            let html = HtmlReport(config: config, dataDir: dataDir)
            return [
                "stale": "\(String(describing: day.staleCount))",
                "devices": "\(day.totalDevices)", "patch": "\(String(describing: day.patchPct))",
                "os current": "\(String(describing: day.osCurrentPct))",
                "score compliance": "\(String(describing: sources.complianceRows?.count))",
                "score patch": "\(String(describing: sources.patchRows?.count))",
                "html policies": "\(html.loadJSONList(kinds: ["policy-status"]).count)",
                "html groups": "\(html.loadJSONList(kinds: ["groups"]).count)",
                "html compliance": "\(html.loadJSONList(kinds: ["device-compliance"]).count)",
            ]
        }
        let bare = try figures(stage(enveloped: false))
        for name in ["stale", "score compliance", "score patch"] {
            XCTAssertNotEqual(bare[name], "nil", "\(bare)")
        }
        XCTAssertEqual(try figures(stage(enveloped: true)), bare)
    }

    /// Every figure of the day's summary file, less what differs between two writes of one folder.
    func testTheWholeSummaryFileIsTheSameFromAnEnvelope() throws {
        func summary(enveloped: Bool) throws -> [String: String] {
            let dataDir = try stage(enveloped: enveloped)
            let summaries = dataDir.appendingPathComponent("summaries", isDirectory: true)
            ReportEngine(config: try ConfigLoader.loadFromString(""), dataDir: dataDir)
                .emitSummaryJSON(summariesDir: summaries, day: now)
            let files = try FileManager.default.contentsOfDirectory(
                at: summaries, includingPropertiesForKeys: nil)
            let file = try XCTUnwrap(files.first { $0.pathExtension == "json" })
            let object = try XCTUnwrap(
                JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
            return try object.mapValues {
                String(decoding: try JSONSerialization.data(
                    withJSONObject: $0, options: [.fragmentsAllowed, .sortedKeys]), as: UTF8.self)
            }
        }
        let (bare, again) = (try summary(enveloped: false), try summary(enveloped: false))
        let enveloped = try summary(enveloped: true)
        let steady = bare.filter { again[$0.key] == $0.value }
        XCTAssertGreaterThan(steady.count, 20, "\(bare.keys.sorted())")
        for (key, value) in steady { XCTAssertEqual(enveloped[key], value, key) }
        XCTAssertEqual(Set(enveloped.keys), Set(bare.keys))
    }

    /// The HTML report's inputs, each list by its count, and the hardware rule's index.
    func testTheHTMLInputsAndTheHardwareRuleReadAnEnvelope() throws {
        func counts(_ dataDir: URL) throws -> [String: Int] {
            let report = HtmlReport(config: try ConfigLoader.loadFromString(""), dataDir: dataDir)
            var found: [String: Int] = [:]
            for (name, value) in Mirror(
                reflecting: report.loadInputs(for: Set(SectionID.allCases))).children {
                if let name, let rows = value as? [[String: Any]] { found[name] = rows.count }
            }
            var policy = SecurityControlPolicy.default
            policy.fileVaultOffHardwareEncrypted = .warning
            found["hardware rule"] = HardwareEncryption.index(dataDir: dataDir, for: policy).count
            return found
        }
        let bare = try counts(stage(enveloped: false))
        XCTAssertGreaterThan(bare.values.filter { $0 > 0 }.count, 5, "\(bare)")
        XCTAssertGreaterThan(bare["hardware rule"] ?? 0, 0)
        XCTAssertEqual(try counts(stage(enveloped: true)), bare)
    }

    /// The day's management figures read the computers list themselves.
    func testTheManagementFiguresReadAnEnvelope() throws {
        func figures(enveloped: Bool) throws -> ManagementSummaryFigures? {
            ReportEngine.managementSummaryFigures(
                dataDir: try stage(enveloped: enveloped), thresholds: ThresholdsConfig(),
                landed: [], maxCacheAgeHours: 0, now: now, onLine: nil)
        }
        let bare = try XCTUnwrap(try figures(enveloped: false))
        XCTAssertEqual("\(try XCTUnwrap(try figures(enveloped: true)))", "\(bare)")
    }

    /// The day's OS share divides the inventory summary's counts, once a feed says what is current.
    func testTheOSShareReadsAnEnvelope() throws {
        func share(enveloped: Bool) throws -> Double? {
            let dataDir = try stage(enveloped: enveloped)
            let feeds = dataDir.appendingPathComponent("sofa", isDirectory: true)
            try FileManager.default.createDirectory(at: feeds, withIntermediateDirectories: true)
            try Data(#"""
                {"OSVersions": [{"OSVersion": "Big Sur 11", "Latest": {
                  "ProductVersion": "11.6.2", "Build": "20G314",
                  "ReleaseDate": "2021-12-13T00:00:00Z", "ActivelyExploitedCVEs": []}}]}
                """#.utf8).write(to: feeds.appendingPathComponent("macos_data_feed.json"))
            let summaries = dataDir.appendingPathComponent("summaries", isDirectory: true)
            ReportEngine(config: try ConfigLoader.loadFromString(""), dataDir: dataDir)
                .emitSummaryJSON(summariesDir: summaries, day: now)
            return try XCTUnwrap(SummaryJSONParser.parseDirectory(summaries).first).osCurrentPct
        }
        let bare = try XCTUnwrap(try share(enveloped: false))
        XCTAssertEqual(try share(enveloped: true), bare)
    }

    /// `-1e400` reads as infinite (`1e400` is refused), and writing that back raises an exception
    /// `try` does not catch.
    func testANumberTooLargeForJSONLeavesTheEnvelopeAsItIs() {
        let saved = Data(#"{"totalCount": 1, "results": [{"id": -1e400}]}"#.utf8)
        XCTAssertEqual(saved.unwrappingResults, saved)
        XCTAssertEqual(saved.nullAsEmptyList, saved)
    }

    /// The overview says what the fleet's total counted.
    func testTheFleetScopeReadsAnOverviewInAnEnvelope() throws {
        let bare = try XCTUnwrap(SummaryScopeRun.overviewRows(dataDir: try stage(enveloped: false)))
        XCTAssertFalse(bare.isEmpty)
        let enveloped = SummaryScopeRun.overviewRows(dataDir: try stage(enveloped: true))
        XCTAssertEqual(enveloped?.count, bare.count)
    }

    func testConfigDoctorsMacCountReadsAnEnvelope() throws {
        let bare = ConfigDoctorService.loadComputersCount(dataDir: try stage(enveloped: false))
        XCTAssertGreaterThan(bare ?? 0, 0)
        XCTAssertEqual(
            ConfigDoctorService.loadComputersCount(dataDir: try stage(enveloped: true)), bare)
    }

    /// What the collect plan reads of the fleet: a side with no devices is not collected.
    func testTheCollectPlanReadsTheOverviewInItsEnvelope() throws {
        let bare = FleetState.load(dataDir: try stage(enveloped: false), now: now)
        XCTAssertNotEqual(bare, .unknown)
        XCTAssertEqual(FleetState.load(dataDir: try stage(enveloped: true), now: now), bare)
    }

    /// The inventory CSV merges the extension attribute results into each Mac's row.
    func testTheInventoryCSVIsTheSameFromAnEnvelope() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-envelope-\(UUID().uuidString)", isDirectory: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
        addTeardownBlock {
            unsetenv("JRC_TEST_WORKSPACES_ROOT")
            try? FileManager.default.removeItem(at: root)
        }
        var written: [String] = []
        for enveloped in [false, true] {
            let workspace = root.appendingPathComponent("envelope", isDirectory: true)
            try? FileManager.default.removeItem(at: workspace)
            _ = try stage(
                enveloped: enveloped, at: workspace.appendingPathComponent("jamf-cli-data"))
            try Data("jamf_cli:\n  profile: envelope\n".utf8)
                .write(to: workspace.appendingPathComponent("config.yaml"))
            // The fixture's results are of another fleet: one that names a Mac of this one.
            let results = Data(#"[{"computer_id": "21", "ea_name": "Site", "value": "HQ-9"}]"#.utf8)
            let folder = workspace.appendingPathComponent("jamf-cli-data/ea-results")
            for file in try FileManager.default.contentsOfDirectory(
                at: folder, includingPropertiesForKeys: nil) {
                try (enveloped ? inEnvelope(results) : results).write(to: file)
            }
            let url = workspace.appendingPathComponent("inventory.csv")
            try await ReportEngine.inventoryCSV(
                profile: "envelope", workspacePaths: WorkspacePaths.self, outputURL: url)
            written.append(try String(contentsOf: url, encoding: .utf8))
        }
        XCTAssertTrue(written[0].contains("HQ-9"), written[0])
        XCTAssertEqual(written[1], written[0])
    }

    func testTheSingleFileReadersTakeTheEnvelope() throws {
        let serials = Data(#"[{"serial": "S1", "count": 2, "computers": []}]"#.utf8)
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-envelope-\(UUID().uuidString).json")
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        try serials.write(to: url)
        let bare = DuplicateSerialService.load(url: url)
        XCTAssertTrue(bare.isDetected)
        try inEnvelope(serials).write(to: url)
        XCTAssertEqual(DuplicateSerialService.load(url: url), bare)
        let agents = Data(#"[{"installerVersion": "7.1"}]"#.utf8)
        XCTAssertEqual(
            ProtectAgentHealthLoader.installerVersions(try inEnvelope(agents)), ["7.1"])
        let audit = Data(
            #"[{"name": "No FileVault", "affected": 1, "category": "", "recommendation": "", "#
                .utf8) + Data(#""severity": "WARNING"}]"#.utf8)
        guard case .rows(let rows) = AuditRows.newest(try inEnvelope(audit), of: AuditFinding.self)
        else { return XCTFail("the audit was not read") }
        XCTAssertEqual(rows.count, 1)
        // A page of a longer list: the total is the count, not the rows of the page.
        XCTAssertEqual(MobileFleetService.deviceCount(fromMobileDevicesListData: Data(
            #"{"totalCount": 40, "results": [{"id": "1", "name": "iPad"}]}"#.utf8)), 40)
    }

    /// What is no list in an envelope reaches each decoder as it is.
    func testOnlyAListUnderResultsIsUnwrapped() {
        func read(_ text: String) -> String {
            String(decoding: Data(text.utf8).unwrappingResults, as: UTF8.self)
        }
        XCTAssertEqual(read(" \n{\"results\": [1, 2], \"totalCount\": 2}"), "[1,2]")
        for text in ["{}", #"{"results": "none"}"#, #"{"results": null}"#, #"{"results": [1"#,
                     #"{"data": []}"#, #"[{"results": []}]"#, "null", "",
                     #"{"totalCount": 3, "results": [1, 2]}"#] {
            XCTAssertEqual(read(text), text)
        }
    }

    /// One page of a longer list is not the list: each way of reading it gives "not read", where
    /// its rows would count a part of the fleet as the whole.
    func testOnePageOfALongerListIsNotRead() throws {
        let row = #"{"id": "1", "name": "Mac-1", "serial": "S1", "managed": true}"#
        let page = Data(#"{"totalCount": 2, "results": [\#(row)]}"#.utf8)
        let whole = Data(#"{"totalCount": 1, "results": [\#(row)]}"#.utf8)
        let kinds = ["device-compliance"]
        XCTAssertEqual(ReportEngine.snapshotRows(whole, kinds: kinds)?.count, 1)
        XCTAssertNil(ReportEngine.snapshotRows(page, kinds: kinds))
        XCTAssertNil(ReportEngine.recordRows(of: try JSONSerialization.jsonObject(with: page)))
        XCTAssertNil(EAResultRow.decodeSnapshot(page).rows)
        XCTAssertNil(DeviceInventoryService.rows(decoding: page))
        XCTAssertNil(ComputerScoreFacts.decodeSnapshot(page))
        XCTAssertEqual(ComputerScoreFacts.decodeSnapshot(whole)?.count, 1)
        XCTAssertEqual(DeviceInventoryService.rows(decoding: whole)?.count, 1)
        XCTAssertNotNil(EAResultRow.decodeSnapshot(whole).rows)

        let dataDir = try stage(enveloped: false)
        let folder = dataDir.appendingPathComponent("device-compliance", isDirectory: true)
        let file = try XCTUnwrap(try FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: nil).first)
        try whole.write(to: file)
        XCTAssertFalse(FileManager.newestSnapshotIsNotAList(kinds: kinds, in: dataDir))
        try page.write(to: file)
        XCTAssertTrue(FileManager.newestSnapshotIsNotAList(kinds: kinds, in: dataDir))
        let found = try tabs(dataDir)
        XCTAssertEqual(found["not read"], kinds)
        BoundedFile.resetSizeRefusals()
        defer { BoundedFile.resetSizeRefusals() }
        _ = HtmlReport(config: try ConfigLoader.loadFromString(""), dataDir: dataDir)
            .loadJSONList(kinds: kinds)
        XCTAssertEqual(BoundedFile.allOtherRefusals.map(\.sentence), [
            "the device-compliance snapshot was not read: one page of a longer list, not the "
                + "whole of it",
        ], "the cause, not the words for a damaged file")
        XCTAssertTrue(found["Check-in Health"]?.first?.hasPrefix("threw") == true, "\(found)")
    }
}
