import XCTest
@testable import JamfReports

/// Protect's data forwarding, data retention and configuration freeze: what reaches disk, the
/// save path, and the "Protect Settings" tab.
final class ProtectSettingsTests: XCTestCase {
    private var root: URL!
    private let profile = "protect-settings"

    override func setUpWithError() throws {
        try super.setUpWithError()
        root = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("JRC-ProtectSettings-\(UUID().uuidString)", isDirectory: true)
        let workspaces = root.appendingPathComponent("Jamf-Reports", isDirectory: true)
        try FileManager.default.createDirectory(
            at: workspaces.appendingPathComponent(profile, isDirectory: true),
            withIntermediateDirectories: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", workspaces.path, 1)
        addTeardownBlock { unsetenv("JRC_TEST_WORKSPACES_ROOT") }
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
        try super.tearDownWithError()
    }

    private func raw(_ name: String) throws -> Data {
        try Data(contentsOf: TestFixtures.dir("protect-settings/protect-\(name)-get.json"))
    }

    private func reduced(_ kind: String, _ name: String) throws -> [String: Any] {
        let data = try XCTUnwrap(ReportEngine.reducingProtect(kind: kind, data: try raw(name)))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func reduce(_ kind: String, _ json: String) -> [String: Any]? {
        ReportEngine.reducingProtect(kind: kind, data: Data(json.utf8)).flatMap {
            try? JSONSerialization.jsonObject(with: $0) as? [String: Any]
        }
    }

    func testForwardingKeepsOnlyEachDestinationsOnOff() throws {
        let kept = try reduced(ReportEngine.protectDataForwardingKind, "data-forwarding")
        XCTAssertEqual(kept["s3"] as? Bool, true)
        XCTAssertEqual(kept["sentinel"] as? Bool, false)
        XCTAssertEqual(kept["sentinelV2"] as? Bool, false)
        XCTAssertEqual(kept.count, 3)
    }

    func testForwardingLeavesOutADestinationWithNoBooleanEnabled() {
        let kind = ReportEngine.protectDataForwardingKind
        let kept = reduce(kind, #"{"forward":{"s3":{"enabled":1},"sentinel":{},"sentinelV2":{"enabled":true}}}"#)
        XCTAssertEqual(kept?.keys.sorted(), ["sentinelV2"])
    }

    func testRetentionKeepsDaysCountsAndADateOnly() throws {
        let kept = try reduced(ReportEngine.protectDataRetentionKind, "data-retention")
        XCTAssertEqual(kept["databaseLogDays"] as? Int, 76)
        XCTAssertEqual(kept["databaseAlertDays"] as? Int, 78)
        XCTAssertEqual(kept["coldAlertDays"] as? Int, 79)
        XCTAssertEqual(kept["databaseLogRecordCount"] as? Int, 55)
        XCTAssertEqual(kept["databaseAlertRecordCount"] as? Int, 57)
        XCTAssertEqual(kept["updated"] as? String, "2026-12-01T10:00:00Z")
    }

    func testRetentionLeavesOutWhatIsMissingOrWrongTyped() {
        let kind = ReportEngine.protectDataRetentionKind
        let kept = reduce(kind, """
            {"database":{"log":{"recordCount":"12","numberOfDays":7.5},"alert":{"numberOfDays":90}},
             "cold":{"alert":{"numberOfDays":true}},"updated":""}
            """)
        XCTAssertEqual(kept?.keys.sorted(), ["databaseAlertDays"])
    }

    func testFreezeKeepsTheBoolean() throws {
        let kept = try reduced(ReportEngine.protectConfigFreezeKind, "config-freeze")
        XCTAssertEqual(kept["configFreeze"] as? Bool, false)
    }

    func testAWrongShapeSavesNothing() {
        let wrong = ["[]", "null", #"{"a":1}"#, #"{"forward":{}}"#, #"[{"forward":{}}]"#]
        for json in wrong {
            for kind in ReportEngine.protectSettingsKinds {
                XCTAssertNil(ReportEngine.reducingProtect(kind: kind, data: Data(json.utf8)),
                             "\(kind) \(json)")
            }
        }
        XCTAssertNil(reduce(ReportEngine.protectConfigFreezeKind, #"{"configFreeze":"no"}"#))
        XCTAssertNil(reduce(ReportEngine.protectConfigFreezeKind, #"{"configFreeze":0}"#))
    }

    func testRetentionDropsADateWithTextAfterIt() throws {
        let json = #"{"database":{"log":{"numberOfDays":3}},"#
            + #""updated":"2026-12-01T10:00:00Z x=secret"}"#
        let data = try XCTUnwrap(ReportEngine.reducingProtect(
            kind: ReportEngine.protectDataRetentionKind, data: Data(json.utf8)))
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertFalse(text.contains("secret"), text)
        XCTAssertFalse(text.contains("updated"), text)
    }

    func testTheMatrixGatesAndRegistersTheThreeKinds() {
        let matrix = ReportEngine.protectCommandMatrix(profile: "p")
        XCTAssertEqual(Array(matrix.suffix(3).map(\.kind)), [
            ReportEngine.protectDataForwardingKind, ReportEngine.protectDataRetentionKind,
            ReportEngine.protectConfigFreezeKind])
        XCTAssertEqual(Array(matrix.suffix(3).map { Array($0.args.dropFirst(2)) }), [
            ["protect", "data-forwarding", "get", "--output", "json"],
            ["protect", "data-retention", "get", "--output", "json"],
            ["protect", "config-freeze", "get", "--output", "json"]])
        for kind in ReportEngine.protectSettingsKinds {
            XCTAssertNotNil(ReportEngine.jamfCLISkip(kind, installed: "1.37.0"), kind)
            XCTAssertNil(ReportEngine.jamfCLISkip(kind, installed: "1.38.0"), kind)
        }
    }

    /// The real save path: a stub jamf-cli prints the captured payloads, the collect reduces
    /// them, and none of the dropped fields reaches a saved file.
    func testTheProtectCollectSavesOnlyTheReducedSettings() async throws {
        let bin = root.appendingPathComponent("stub-cli")
        let dir = TestFixtures.dir("protect-settings").path
        let script = """
            #!/bin/sh
            case "$4" in
              data-forwarding) cat '\(dir)/protect-data-forwarding-get.json' ;;
              data-retention) cat '\(dir)/protect-data-retention-get.json' ;;
              config-freeze) cat '\(dir)/protect-config-freeze-get.json' ;;
              *) printf '[]' ;;
            esac
            """
        try script.write(to: bin, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bin.path)
        let stub: URL = bin
        let data = try WorkspacePaths.dataDir(for: profile)
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        let lines = LockedLines()
        let landed = try await ReportEngine.protectCollect(
            profile: profile, dataDir: data, locateJamfCLI: { stub },
            readVersion: { _ in "1.38.0" }, onLine: { lines.append($0.text) })
        XCTAssertTrue(ReportEngine.protectSettingsKinds.isSubset(of: landed), "\(landed)")
        let forwarding = try XCTUnwrap(FileManager.newestJSONFile(in: data.appendingPathComponent(
            ReportEngine.protectDataForwardingKind, isDirectory: true)))
        XCTAssertEqual(try String(contentsOf: forwarding, encoding: .utf8),
                       #"{"s3":true,"sentinel":false,"sentinelV2":false}"#)
        // Every file the collect wrote, and every log line: the fixtures' values are "synthetic-…".
        XCTAssertFalse(lines.all.joined().contains("synthetic"), lines.all.joined())
        let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "json" } ?? []
        for file in files where !file.path.contains("Fixtures") {
            let text = try String(contentsOf: file, encoding: .utf8)
            for dropped in ["sharedKey", "bucket", "uuid", "customerId", "azure", "synthetic",
                            "role", "cloudformation", "secretExists", "dcrImmutableId"] {
                XCTAssertFalse(text.lowercased().contains(dropped.lowercased()),
                               "\(file.lastPathComponent) saved \(dropped): \(text)")
            }
        }
    }

    // MARK: Tab

    private func land(_ kind: String, _ json: String, in dir: URL) throws {
        let folder = dir.appendingPathComponent(kind, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try json.write(to: folder.appendingPathComponent("\(kind)_20261213T090000.json"),
                       atomically: true, encoding: .utf8)
    }

    private func rows(_ workbook: Workbook) throws -> [[String]] {
        let sheet = try XCTUnwrap(workbook.sheet(named: "Protect Settings"))
        var byRow: [Int: [Int: String]] = [:]
        for cell in sheet.cells {
            switch cell.value {
            case .string(let text): byRow[cell.row, default: [:]][cell.col] = text
            case .int(let n): byRow[cell.row, default: [:]][cell.col] = "\(n)"
            default: break
            }
        }
        return byRow.keys.sorted().map { row in
            (byRow[row] ?? [:]).sorted { $0.key < $1.key }.map(\.value)
        }
    }

    func testTheTabShowsEachSectionAndNamesAKindThatDidNotLandAsNotCollected() throws {
        let dir = root.appendingPathComponent("tab", isDirectory: true)
        try land(ReportEngine.protectDataForwardingKind, #"{"s3":true,"sentinel":false}"#, in: dir)
        try land(ReportEngine.protectConfigFreezeKind, #"{"configFreeze":true}"#, in: dir)
        let workbook = Workbook()
        try CoreDashboard(config: ReportConfig(), dataDir: dir, workbook: workbook)
            .writeProtectSettings()
        let flat = try rows(workbook).flatMap { $0 }
        XCTAssertTrue(flat.contains("Data forwarding"))
        XCTAssertEqual(try rows(workbook).first { $0.first == "Amazon S3" }, ["Amazon S3", "On"])
        XCTAssertEqual(try rows(workbook).first { $0.first == "Microsoft Sentinel" },
                       ["Microsoft Sentinel", "Off"])
        XCTAssertEqual(try rows(workbook).first { $0.first == "Microsoft Sentinel v2" },
                       ["Microsoft Sentinel v2", "Not reported"])
        XCTAssertEqual(try rows(workbook).first { $0.first == "Configuration freeze" && $0.count == 2 },
                       ["Configuration freeze", "On"])
        let retention = try XCTUnwrap(try rows(workbook).drop { $0.first != "Data retention" }.dropFirst().first)
        XCTAssertEqual(retention, ["Not collected"], "never off or 0")
    }

    func testTheTabShowsRetentionDaysAndRecordCounts() throws {
        let dir = root.appendingPathComponent("retention", isDirectory: true)
        try land(ReportEngine.protectDataRetentionKind, """
            {"databaseLogDays":1,"databaseLogRecordCount":55,"coldAlertDays":365,
             "updated":"2026-12-01T10:00:00Z"}
            """, in: dir)
        let workbook = Workbook()
        try CoreDashboard(config: ReportConfig(), dataDir: dir, workbook: workbook)
            .writeProtectSettings()
        let all = try rows(workbook)
        XCTAssertTrue(all.contains(["Database log retention", "1 day"]))
        XCTAssertTrue(all.contains(["Database log records", "55"]))
        // A record count is a number cell, not text.
        let cells = try XCTUnwrap(workbook.sheet(named: "Protect Settings")).cells
        let label = try XCTUnwrap(cells.first {
            if case .string("Database log records") = $0.value { return true } else { return false }
        })
        let count = try XCTUnwrap(cells.first { $0.row == label.row && $0.col == 1 })
        guard case .int(55) = count.value else { return XCTFail("\(count.value)") }
        XCTAssertTrue(all.contains(["Cold alert retention", "365 days"]))
        XCTAssertTrue(all.contains(["Database alert retention", "Not reported"]))
        XCTAssertTrue(all.contains(["Last updated", "2026-12-01T10:00:00Z"]))
    }

    func testTheTabIsSkippedWhenNoKindLanded() {
        let dir = root.appendingPathComponent("none", isDirectory: true)
        let workbook = Workbook()
        XCTAssertThrowsError(try CoreDashboard(
            config: ReportConfig(), dataDir: dir, workbook: workbook).writeProtectSettings())
        XCTAssertNil(workbook.sheet(named: "Protect Settings"))
    }

    func testTheTabFollowsProtectPlansInBothWorkbooks() throws {
        let names = CoreDashboard.protectSheetNames
        XCTAssertEqual(names.firstIndex(of: "Protect Settings"),
                       names.firstIndex(of: "Protect Plans").map { $0 + 1 })
        let pro = CoreDashboard(config: ReportConfig(), dataDir: root, workbook: Workbook())
            .sheetPlan.map(\.name)
        XCTAssertTrue(pro.contains("Protect Settings"))
        XCTAssertTrue(SchoolDashboard.sheetNames.contains("Protect Settings"))
    }

    func testTheTabIsWrittenIntoTheSchoolWorkbookWithProtect() throws {
        let dir = root.appendingPathComponent("school", isDirectory: true)
        try land(ReportEngine.protectConfigFreezeKind, #"{"configFreeze":false}"#, in: dir)
        let config = try ConfigLoader.loadFromString(
            "school_cli:\n  enabled: true\nprotect:\n  enabled: true\n  profile: p\n")
        let on = Workbook()
        SchoolDashboard(config: config, dataDir: dir, workbook: on, now: .testNoon).writeAll()
        XCTAssertNotNil(on.sheet(named: "Protect Settings"))
        let off = Workbook()
        SchoolDashboard(
            config: try ConfigLoader.loadFromString("school_cli:\n  enabled: true\n"),
            dataDir: dir, workbook: off, now: .testNoon).writeAll()
        XCTAssertNil(off.sheet(named: "Protect Settings"))
    }
}

/// Log lines from a collect, which may call back off the test's thread.
private final class LockedLines: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []
    func append(_ line: String) { lock.lock(); lines.append(line); lock.unlock() }
    var all: [String] { lock.lock(); defer { lock.unlock() }; return lines }
}
