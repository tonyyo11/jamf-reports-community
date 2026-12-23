import XCTest
@testable import JamfReports

/// The "Action Logs" tab and the fact behind it. Every state the tab cannot show counts in has its
/// own sentence; none reads as 0, empty or success. Every status other than COMPLETED comes from
/// `action-logs-list-synthetic-unobserved.json`: synthetic, unobserved.
final class ActionLogsSheetTests: XCTestCase {

    private let kind = ServerHealth.actionLogsKind
    /// 2026-12-22T12:00:00Z, when the synthetic list is reduced.
    private let landed = Date(timeIntervalSince1970: 1_797_940_800)

    private func dataDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-action-logs-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    private func land(_ fixture: String, in dir: URL, stamp: String = "20261222T120000") throws {
        let list = try String(
            contentsOf: TestFixtures.dir("server-health/\(fixture)"), encoding: .utf8)
        let saved = try XCTUnwrap(ServerHealthReduction.reduce(
            kind: kind, payload: Data(list.utf8), now: landed))
        let folder = dir.appendingPathComponent(kind, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try saved.write(to: folder.appendingPathComponent("\(kind)_\(stamp).json"))
    }

    private func store(_ dir: URL) -> StateFileStore {
        StateFileStore(directory: dir.appendingPathComponent("state"))
    }

    private func refuse(_ dir: URL, exit: Int32, cause: FailureCause.Kind, names: [String] = []) {
        store(dir).record(
            .failed(exitCode: exit), report: kind, at: landed,
            cause: FailureCause(kind: cause, names: names, hint: nil, exitCode: exit))
    }

    private func write(
        _ dir: URL, optIn: Set<String>? = nil, now: Date? = nil
    ) throws -> Worksheet? {
        let workbook = Workbook()
        try Localization.english {
            try CoreDashboard(
                config: ReportConfig(), dataDir: dir, workbook: workbook,
                optInKinds: optIn ?? [kind], now: now ?? landed.addingTimeInterval(3_600))
                .writeActionLogs()
        }
        return workbook.sheet(named: "Action Logs")
    }

    private func strings(_ sheet: Worksheet?) -> [String] {
        (sheet?.cells ?? []).compactMap { cell in
            if case .string(let text) = cell.value { return text } else { return nil }
        }
    }

    private func number(_ sheet: Worksheet, row label: String, column header: String) -> Int? {
        let cells = sheet.cells
        guard let headerCell = cells.first(where: {
                  if case .string(header) = $0.value { return true } else { return false } }),
              let rowCell = cells.first(where: {
                  if case .string(label) = $0.value, $0.col == 0 { return true } else { return false } })
        else { return nil }
        let hit = cells.first { $0.row == rowCell.row && $0.col == headerCell.col }
        if case .int(let value)? = hit?.value { return value }
        return nil
    }

    // Row 8: not opted in, no tab, even with a snapshot on disk. The writer skips with a reason
    // instead of returning, so the registry does not count a tab that was never written.
    func testNotOptedInWritesNoTab() throws {
        let dir = try dataDir()
        try land("action-logs-list.json", in: dir)
        XCTAssertThrowsError(try write(dir, optIn: [])) { error in
            XCTAssertEqual((error as? SheetSkippable)?.skipReason,
                           "action-logs is not switched on in jamf_cli.collect_opt_in")
        }
        let workbook = Workbook()
        let dash = CoreDashboard(config: ReportConfig(), dataDir: dir, workbook: workbook,
                                 optInKinds: [])
        let result = SheetRegistry(plan: dash.sheetPlan).writeSelected(
            template: CustomTemplate(includedSheets: [.actionLogs]), onLine: { _ in })
        XCTAssertEqual(result.written, [])
        XCTAssertNil(workbook.sheet(named: "Action Logs"))
    }

    // Row 1 and 5: the grid counts, with the day and the window in the header.
    func testTheCapturedRowIsInTheGrid() throws {
        let dir = try dataDir()
        try land("action-logs-list.json", in: dir)
        let sheet = try XCTUnwrap(try write(dir))
        XCTAssertEqual(number(sheet, row: "Delete", column: "Completed"), 1)
        XCTAssertEqual(number(sheet, row: "Delete", column: "Total"), 1)
        let all = strings(sheet)
        XCTAssertTrue(all.contains { $0.contains("As of 2026-12-22") && $0.contains("last 30 days")
            && $0.contains("waiting actions of any age") }, "\(all)")
    }

    // Rows 3, 4, 26: every status has its own column; what is not recognised is a row of its own.
    func testEveryStatusHasAColumnAndNotRecognisedItsOwnRow() throws {
        let dir = try dataDir()
        try land("action-logs-list-synthetic-unobserved.json", in: dir)
        let sheet = try XCTUnwrap(try write(dir))
        XCTAssertEqual(number(sheet, row: "Delete", column: "Completed"), 2)
        XCTAssertEqual(number(sheet, row: "Delete", column: "Mixed"), 1)
        XCTAssertEqual(number(sheet, row: "Wipe", column: "Awaiting approval"), 1)
        XCTAssertEqual(number(sheet, row: "Lock", column: "Not executed"), 1)
        XCTAssertEqual(number(sheet, row: "Lock", column: "Pending"), 2)
        XCTAssertEqual(number(sheet, row: "Unmanage", column: "Canceled"), 1)
        XCTAssertEqual(number(sheet, row: "Not recognised, any age", column: "Total"), 4)
    }

    // Row 7: an empty list is a sentence, never a grid of zeros.
    func testAnEmptyListIsOneSentenceNotAZeroGrid() throws {
        let dir = try dataDir()
        let folder = dir.appendingPathComponent(kind, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try ServerHealthReduction.reduce(kind: kind, payload: Data("[]".utf8), now: landed)!
            .write(to: folder.appendingPathComponent("\(kind)_20261222T120000.json"))
        let sheet = try XCTUnwrap(try write(dir))
        let all = strings(sheet)
        XCTAssertTrue(all.contains("No action logs in the last 30 days"), "\(all)")
        XCTAssertFalse(all.contains("Completed"), "no grid")
    }

    // Rows 25 and 28: opted in, never collected.
    func testOptedInAndNeverCollectedSaysSo() throws {
        let sheet = try XCTUnwrap(try write(try dataDir()))
        let all = strings(sheet)
        XCTAssertTrue(all.contains { $0.hasPrefix("Not collected yet") }, "\(all)")
        // With no snapshot date the header says the window once.
        let generated = ISO8601Time.string(landed.addingTimeInterval(3_600))
        XCTAssertTrue(all.contains(
            "Last 30 days; waiting actions of any age | Generated: \(generated)"), "\(all)")
        XCTAssertTrue(all.contains { $0.contains("1.40.0") && $0.contains("Platform") },
                      "it names what a missing source usually is: an older jamf-cli, a Platform login")
        XCTAssertFalse(all.contains("Completed"), "no zero grid")
    }

    private func logLines(_ dir: URL) throws -> [String] {
        let lines = ProductGuardLines()
        try Localization.english {
            try CoreDashboard(
                config: ReportConfig(), dataDir: dir, workbook: Workbook(), onLine: lines.add,
                optInKinds: [kind], now: landed.addingTimeInterval(3_600)).writeActionLogs()
        }
        return lines.all
    }

    // A source never collected is not an unreadable one: no warning, only the sentence above.
    func testNeverCollectedLogsNoWarning() throws {
        XCTAssertEqual(try logLines(try dataDir()), [])
    }

    // "Could not be read" is for a snapshot that is on disk and fails to read.
    func testAnUnreadableSnapshotLogsTheWarning() throws {
        let dir = try dataDir()
        let folder = dir.appendingPathComponent(kind, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: folder.appendingPathComponent("\(kind)_20261222T120000.json"))
        XCTAssertEqual(try logLines(dir),
                       ["[warn] Action Logs: the action-logs snapshot could not be read."])
    }

    // Rows 11 and 28: exit 5 with no snapshot yet.
    func testARefusalBeforeAnySnapshotNamesThePrivilege() throws {
        let dir = try dataDir()
        refuse(dir, exit: 5, cause: .missingPermission, names: ["View Event Logs"])
        let sheet = try XCTUnwrap(try write(dir))
        XCTAssertTrue(strings(sheet).contains { $0.hasPrefix("Not permitted: View Event Logs") },
                      "\(strings(sheet))")
    }

    // Row 13: a site-limited login gets the site sentence; an unjudged one names both causes; an
    // API client (not applicable) and a whole-fleet login get the privilege alone.
    func testTheSiteStatesAreWordedApart() throws {
        func sentence(_ scope: SiteScope?) throws -> [String] {
            let dir = try dataDir()
            refuse(dir, exit: 5, cause: .missingPermission, names: ["View Event Logs"])
            if let scope {
                try SiteScopeRecord(scope: scope, collectedAt: landed, profile: "p")
                    .save(stateDir: dir.appendingPathComponent("state"))
            }
            return strings(try write(dir))
        }
        let limited = try sentence(.limited(computers: .init(seen: 1, total: 4), mobileDevices: nil))
        XCTAssertTrue(limited.contains { $0.contains("limited to some sites") }, "\(limited)")
        XCTAssertFalse(limited.contains { $0.hasPrefix("Not permitted: View Event Logs") })
        for scope in [nil, SiteScope.unknown] {
            let unknown = try sentence(scope)
            XCTAssertTrue(unknown.contains {
                $0.contains("View Event Logs") && $0.contains("limited to some sites")
            }, "\(unknown)")
        }
        for scope in [SiteScope.notApplicable, .whole] {
            let plain = try sentence(scope)
            XCTAssertTrue(plain.contains { $0 == "Not permitted: View Event Logs" }, "\(plain)")
            XCTAssertFalse(plain.contains { $0.contains("limited to some sites") })
        }
    }

    // Row 14: exit 4 reads "Not set up on this server".
    func testNotSetUpOnThisServer() throws {
        let dir = try dataDir()
        refuse(dir, exit: 4, cause: .notConfiguredOnServer)
        XCTAssertTrue(strings(try write(dir)).contains("Not set up on this server"))
    }

    // Row 15: a failure after a landing keeps the counts, dated; a failure with none says why.
    func testAFailureAfterALandingKeepsTheCountsDated() throws {
        let dir = try dataDir()
        try land("action-logs-list.json", in: dir)
        refuse(dir, exit: 1, cause: .serverUnreachable)
        let sheet = try XCTUnwrap(try write(dir))
        XCTAssertEqual(number(sheet, row: "Delete", column: "Completed"), 1)
        XCTAssertTrue(strings(sheet).contains { $0.contains("As of 2026-12-22") }, "dated")
        XCTAssertTrue(strings(sheet).contains { $0.contains("no longer measured") })
    }

    func testAFailureWithNoSnapshotNamesItsCause() throws {
        let dir = try dataDir()
        refuse(dir, exit: 1, cause: .serverUnreachable)
        XCTAssertTrue(strings(try write(dir)).contains { $0.hasPrefix("Could not be collected: ") })
    }

    // Row 16: a link at the newest stamp, an oversize file and an undecodable one.
    func testAPlantedOrDamagedSnapshotCouldNotBeRead() throws {
        let link = try dataDir()
        let folder = link.appendingPathComponent(kind, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: folder.appendingPathComponent("\(kind)_20261222T120000.json"),
            withDestinationURL: URL(fileURLWithPath: "/etc/hosts"))
        XCTAssertTrue(strings(try write(link)).contains("Could not be read"))

        let junk = try dataDir()
        let junkFolder = junk.appendingPathComponent(kind, isDirectory: true)
        try FileManager.default.createDirectory(at: junkFolder, withIntermediateDirectories: true)
        for (index, body) in [#"{"byTypeStatus":{"DELETE":{"COMPLETED":"many"}}}"#,
                              #"{"byTypeStatus":{"ERASE":{"COMPLETED":1}},"notRecognised":0,"windowDays":30}"#,
                              "not json"].enumerated() {
            try Data(body.utf8).write(
                to: junkFolder.appendingPathComponent("\(kind)_2026122\(index)T120000.json"))
            XCTAssertTrue(strings(try write(junk)).contains("Could not be read"), body)
            try FileManager.default.removeItem(
                at: junkFolder.appendingPathComponent("\(kind)_2026122\(index)T120000.json"))
        }
        let big = try dataDir()
        let bigFolder = big.appendingPathComponent(kind, isDirectory: true)
        try FileManager.default.createDirectory(at: bigFolder, withIntermediateDirectories: true)
        try Data(count: 6_000_000).write(
            to: bigFolder.appendingPathComponent("\(kind)_20261222T120000.json"))
        XCTAssertTrue(strings(try write(big)).contains("Could not be read"))
    }

    // Row 17: a snapshot older than max_cache_age_hours keeps its counts with its date.
    func testAStaleSnapshotShowsItsCountsWithTheDate() throws {
        let dir = try dataDir()
        try land("action-logs-list.json", in: dir)
        let loaded = ServerHealth.loadActionLogs(
            dataDir: dir, now: landed.addingTimeInterval(10 * 86_400), maxAgeHours: 24)
        guard case .value(.actionLogs(let figure), let stale) = loaded.0 else {
            return XCTFail("\(loaded.0)")
        }
        XCTAssertEqual(figure.count(type: "DELETE", status: "COMPLETED"), 1)
        XCTAssertNotNil(stale)
        let fresh = ServerHealth.loadActionLogs(
            dataDir: dir, now: landed.addingTimeInterval(3_600), maxAgeHours: 24)
        guard case .value(.actionLogs, let none) = fresh.0 else { return XCTFail("\(fresh.0)") }
        XCTAssertNil(none, "inside the window nothing is stale")
        XCTAssertFalse(strings(try write(dir)).contains { $0.contains("no longer measured") })
    }

    // A zero that is no longer measured is dated, not shown as a current zero.
    func testAStaleZeroIsDatedToo() throws {
        let dir = try dataDir()
        let folder = dir.appendingPathComponent(kind, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try ServerHealthReduction.reduce(kind: kind, payload: Data("[]".utf8), now: landed)!
            .write(to: folder.appendingPathComponent("\(kind)_20261222T120000.json"))
        refuse(dir, exit: 1, cause: .serverUnreachable)
        let all = strings(try write(dir))
        XCTAssertTrue(all.contains { $0.hasPrefix("No action logs in the last 30 days (As of 2026-12-22") },
                      "\(all)")
    }

    // Row 12: a refusal after a landing is an ordinary failure; the counts stay, dated.
    func testARefusalAfterALandingKeepsTheCountsNotThePrivilegeLine() throws {
        let dir = try dataDir()
        try land("action-logs-list.json", in: dir)
        refuse(dir, exit: 5, cause: .missingPermission, names: ["View Event Logs"])
        let sheet = try XCTUnwrap(try write(dir))
        XCTAssertEqual(number(sheet, row: "Delete", column: "Completed"), 1)
        XCTAssertTrue(strings(sheet).contains { $0.contains("no longer measured") })
        XCTAssertFalse(strings(sheet).contains { $0.hasPrefix("Not permitted") })
    }

    // Each damaged field alone makes a snapshot this reader did not write.
    func testDecodeRejectsEachDamagedField() {
        let good: [String: Any] = [
            "windowDays": 30, "notRecognised": 0, "byTypeStatus": ["DELETE": ["COMPLETED": 1]],
        ]
        XCTAssertNotNil(ServerHealth.ActionLogs.decode(good))
        func damaged(_ key: String, _ value: Any) -> Any {
            var copy = good
            copy[key] = value
            return copy
        }
        let bad: [Any] = [
            damaged("windowDays", 7), damaged("notRecognised", -1), damaged("notRecognised", 1.5),
            damaged("byTypeStatus", ["DELETE": ["QUEUED": 1]]),
            damaged("byTypeStatus", ["ERASE": ["COMPLETED": 1]]),
            damaged("byTypeStatus", ["DELETE": ["COMPLETED": -2]]),
            damaged("byTypeStatus", ["DELETE": ["COMPLETED": "many"]]),
            damaged("byTypeStatus", ["DELETE": 3]), "not a record",
            damaged("byTypeStatus", ["DELETE": ["PENDING": 9e18, "FAILED": 9e18]]),
        ]
        for object in bad {
            XCTAssertNil(ServerHealth.ActionLogs.decode(object), "\(object)")
        }
    }

    // The tab sits after Management Settings, in both templates and the plan.
    func testThePositionIsAfterManagementSettings() {
        for sheets in [FullInstanceTemplate().includedSheets, OperationalTemplate().includedSheets] {
            XCTAssertEqual(Array(sheets.suffix(2)), [.managementSettings, .actionLogs])
        }
        let plan = CoreDashboard(
            config: ReportConfig(), dataDir: FileManager.default.temporaryDirectory,
            workbook: Workbook()).sheetPlan.map(\.name)
        XCTAssertEqual(Array(plan.suffix(2)), ["Management Settings", "Action Logs"])
        XCTAssertFalse(SchoolDashboard.sheetNames.contains("Action Logs"))
        XCTAssertTrue(CustomSheetGroup.allGroups.flatMap(\.sheets).contains(.actionLogs))
    }
}
