import XCTest
@testable import JamfReports

/// The workbook's Management Health tab. Every Mac and instance is invented.
final class ManagementHealthReportsTests: XCTestCase {

    private var roots: [URL] = []

    override func tearDown() {
        for root in roots { try? FileManager.default.removeItem(at: root) }
        roots.removeAll()
        super.tearDown()
    }

    // MARK: - Fixtures

    /// Local noon plus whole days, so the calendar day holds at any time of day.
    private func iso(days: Double) -> String {
        let noon = Calendar.current.startOfDay(for: Date()).addingTimeInterval(43_200)
        return ISO8601DateFormatter().string(from: noon.addingTimeInterval(days * 86_400))
    }

    private func day(_ offset: Int) -> String {
        let date = Calendar.current.date(byAdding: .day, value: offset, to: Date()) ?? Date()
        return CoreDashboard.dayText(date)
    }

    private func mac(
        _ id: Int, name: String? = nil, profile: Int? = nil, approved: Bool? = nil
    ) -> [String: Any] {
        var general: [String: Any] = [
            "name": name ?? "Mac-\(id)", "managed": true, "lastCheckIn": iso(days: -1),
            "reportDate": iso(days: -1), "remoteManagement": ["managed": true],
        ]
        if let profile { general["mdmProfileExpiration"] = iso(days: Double(profile)) }
        if let approved { general["userApprovedMdm"] = approved }
        return ["id": String(id), "general": general,
                "hardware": ["serialNumber": "SER\(id)"],
                "operatingSystem": ["version": "26.0"], "security": ["recoveryLockEnabled": id == 1]]
    }

    private var fleet: [[String: Any]] {
        [mac(1, profile: -5), mac(2, profile: 10, approved: false), mac(3), mac(4, approved: true)]
    }

    private func dashboard(
        computers: [[String: Any]]?, instances: [[String: Any]]? = nil,
        serverVersion: String? = nil, now: Date = Date()
    ) throws -> CoreDashboard {
        let root = GoldenFleetWorkspace.freshRoot()
        roots.append(root)
        let dataDir = root.appendingPathComponent("data", isDirectory: true)
        let anchor = GoldenFleetClock.anchorNoon()
        if let computers {
            try GoldenFleetWorkspace.writeSnapshot(
                kind: "computers", dataDir: dataDir, at: anchor, rows: computers)
        }
        if let instances {
            try GoldenFleetWorkspace.writeSnapshot(
                kind: "device-enrollment-instances", dataDir: dataDir, at: anchor,
                rows: instances)
        }
        if let serverVersion {
            let kind = dataDir.appendingPathComponent(ReportEngine.jamfProVersionKind)
            try FileManager.default.createDirectory(at: kind, withIntermediateDirectories: true)
            try Data(#"{"version": "\#(serverVersion)"}"#.utf8)
                .write(to: kind.appendingPathComponent("jamf-pro-version_2026-12-01_080000.json"))
        }
        return CoreDashboard(
            config: try ConfigLoader.loadFromString(""), dataDir: dataDir, workbook: Workbook(),
            now: now)
    }

    private func text(_ value: CellValue) -> String {
        switch value {
        case .string(let s): s
        case .int(let i): String(i)
        case .double(let d): String(d)
        case .bool(let b): String(b)
        case .blank: ""
        }
    }

    /// Each row of the sheet as column to text.
    private func rows(_ dash: CoreDashboard) throws -> [[Int: String]] {
        let cells = try XCTUnwrap(
            dash.workbook.sheet(named: "Management Health")?.dedupedCells, "no sheet")
        return Dictionary(grouping: cells, by: \.row).sorted { $0.key < $1.key }
            .map { Dictionary(uniqueKeysWithValues: $0.value.map { ($0.col, text($0.value)) }) }
    }

    private func row(_ all: [[Int: String]], _ label: String) throws -> [Int: String] {
        try XCTUnwrap(all.first { $0[0] == label }, "no row \(label)")
    }

    // MARK: - Registration

    func testTheSheetIsRegisteredAfterCheckinHealthAndInTheTemplates() throws {
        XCTAssertEqual(SheetID.managementHealth.rawValue, "Management Health")
        let names = try dashboard(computers: nil).sheetPlan.map(\.name)
        let checkin = try XCTUnwrap(names.firstIndex(of: "Check-in Health"))
        XCTAssertEqual(names[checkin + 1], "Management Health")
        XCTAssertTrue(FullInstanceTemplate().includedSheets.contains(.managementHealth))
        XCTAssertTrue(OperationalTemplate().includedSheets.contains(.managementHealth))
        XCTAssertTrue(SecurityPostureTemplate().includedSheets.contains(.managementHealth))
    }

    // MARK: - Layout

    func testSummaryCountsComeFromTheCalculatorWithTheirDenominators() throws {
        let dash = try dashboard(computers: fleet)
        try dash.writeManagementHealth()
        let all = try rows(dash)
        XCTAssertEqual(all.first { $0[0] == "Finding" }, [0: "Finding", 1: "Macs", 2: "Evaluated",
                                                          3: "Kind"])
        // Two Macs report a profile date; one of them has expired.
        XCTAssertEqual(try row(all, "MDM profile expired"),
                       [0: "MDM profile expired", 1: "1", 2: "2", 3: "Gap"])
        XCTAssertEqual(try row(all, "MDM profile expiring, still checking in")[1], "1")
        // Two Macs report approval; one is not approved.
        XCTAssertEqual(try row(all, "MDM not user-approved"),
                       [0: "MDM not user-approved", 1: "1", 2: "2", 3: "Gap"])
        // A finding no Mac reports has no row, never 0 of 0.
        XCTAssertNil(all.first { $0[0] == "Not supervised" })
    }

    func testTogglesShowOnOffAndNotReported() throws {
        let dash = try dashboard(computers: fleet)
        try dash.writeManagementHealth()
        let all = try rows(dash)
        XCTAssertEqual(try row(all, "Recovery Lock"),
                       [0: "Recovery Lock", 1: "1", 2: "3", 3: "0"])
        XCTAssertNil(all.first { $0[0] == "Lockdown Mode" })
    }

    func testValuesBlockShowsTheFiveMostCommonAndCountsTheRest() throws {
        let computers = (1...8).map { id -> [String: Any] in
            var row = mac(id)
            row["security"] = ["attestationStatus": "FAIL_\(id)"]
            return row
        }
        let dash = try dashboard(computers: computers)
        try dash.writeManagementHealth()
        let all = try rows(dash)
        let title = ManagementReport.title(.attestationProblem)
        let ofField = all.filter { $0[0] == title && $0[1] != nil }
        XCTAssertEqual(ofField.filter { $0[1]?.hasPrefix("FAIL_") == true }.count,
                       ManagementHealth.maxShownValues)
        XCTAssertEqual(ofField.last?[1], "… and 3 more values")
    }

    func testDetailListsGapsFirstWithValueAndDays() throws {
        let dash = try dashboard(computers: fleet)
        try dash.writeManagementHealth()
        let all = try rows(dash)
        let head = try XCTUnwrap(all.firstIndex { $0[0] == "Computer" })
        XCTAssertEqual(all[head], [0: "Computer", 1: "Serial", 2: "Finding", 3: "Value",
                                   4: "Days"])
        let detail = Array(all[(head + 1)...])
        XCTAssertEqual(detail.map { $0[2] ?? "" }, [
            "MDM profile expired", "MDM not user-approved", "MDM profile expiring, still checking in",
        ])
        XCTAssertEqual(detail[0], [0: "Mac-1", 1: "SER1", 2: "MDM profile expired",
                                   3: day(-5), 4: "-5"])
        XCTAssertEqual(detail[1][3], "No")
        XCTAssertEqual(detail[2][4], "10")
    }

    func testTheBinaryRowNamesTheServerVersionWhenItWasCollected() throws {
        func binary(_ id: Int, _ version: String) -> [String: Any] {
            var row = mac(id)
            var general = row["general"] as? [String: Any] ?? [:]
            general["jamfBinaryVersion"] = version
            row["general"] = general
            return row
        }
        let fleet = [binary(1, "11.33.3-t1"), binary(2, "11.33.0")]
        let server = try dashboard(computers: fleet, serverVersion: "11.34.1-t1700000000000")
        try server.writeManagementHealth()
        let behind = try row(try rows(server), "Jamf binary behind the server version (11.34)")
        XCTAssertEqual(behind[1], "2")
        XCTAssertEqual(behind[2], "2")

        let noServer = try dashboard(computers: fleet)
        try noServer.writeManagementHealth()
        XCTAssertFalse(
            try rows(noServer).contains { ($0[0] ?? "").hasPrefix("Jamf binary behind") },
                       "one fleet version and no server version: no figure, as before")
    }

    func testANameThatStartsLikeAFormulaIsEscaped() throws {
        let dash = try dashboard(computers: [mac(1, name: "=cmd|calc", profile: -5)])
        try dash.writeManagementHealth()
        let cells = try XCTUnwrap(dash.workbook.sheet(named: "Management Health")?.dedupedCells)
        XCTAssertFalse(cells.contains { text($0.value).hasPrefix("=") })
        XCTAssertTrue(cells.contains { text($0.value).contains("=cmd|calc") })
    }

    // MARK: - Enrollment instances

    func testInstancesAreNotCollectedUnreadableOrListed() throws {
        let none = try dashboard(computers: fleet)
        try none.writeManagementHealth()
        XCTAssertTrue(try rows(none).contains { $0[0] == "Enrollment instances not collected." })

        let listed = try dashboard(
            computers: fleet,
            instances: [["name": "Placeholder Instance", "tokenExpirationDate": day(10)],
                        ["name": "Other Instance", "tokenExpirationDate": day(-3)]])
        try listed.writeManagementHealth()
        let all = try rows(listed)
        XCTAssertEqual(try row(all, "Placeholder Instance"),
                       [0: "Placeholder Instance", 1: day(10), 2: "10", 3: "Expiring"])
        XCTAssertEqual(try row(all, "Other Instance")[3], "Expired")
        XCTAssertEqual(try row(all, "Other Instance")[2], "-3")
    }

    // MARK: - Skipped

    func testNoComputersSnapshotWritesNoSheet() throws {
        let dash = try dashboard(computers: nil)
        XCTAssertThrowsError(try dash.writeManagementHealth())
        XCTAssertNil(dash.workbook.sheet(named: "Management Health"))
    }

    /// Rows that carry none of the fields judge nothing, which is not "no gaps".
    private var bareFleet: [[String: Any]] {
        [1, 2].map { id in
            ["id": String(id),
             "general": ["name": "Mac-\(id)", "managed": true, "lastCheckIn": iso(days: -1),
                         "reportDate": iso(days: -1), "remoteManagement": ["managed": true]],
             "hardware": ["serialNumber": "SER\(id)"], "operatingSystem": ["version": "26.0"]]
        }
    }

    func testRowsWithNoManagementFieldsWriteNoSheet() throws {
        let dash = try dashboard(computers: bareFleet)
        XCTAssertThrowsError(try dash.writeManagementHealth())
        XCTAssertNil(dash.workbook.sheet(named: "Management Health"))
        let health = ManagementHealth(
            records: bareFleet.map { DeviceInventoryService.recordFromComputer($0, source: "t") },
            rule: StaleRule(days: 30), now: Date(), sections: .empty, diskLevels: .defaults)
        XCTAssertFalse(health.judgedAnything)
        XCTAssertFalse(health.judgedGapsOrWarnings)
        XCTAssertNil(ManagementCard.build(health: health, tokens: .empty))
    }

    func testJudgedWithNoGapsSaysSoAndAFlagOnlyFleetDoesNot() throws {
        let clear = try dashboard(computers: [mac(1, approved: true)])
        try clear.writeManagementHealth()
        XCTAssertTrue(try rows(clear).contains { $0[0] == "No Mac has a management gap or warning." })
        // Only a neutral count was judged: no gap or warning figure, so no "none" sentence.
        var row = mac(1)
        row["general"] = (row["general"] as? [String: Any] ?? [:])
            .merging(["supervised": false]) { $1 }
        let neutral = try dashboard(computers: [row])
        try neutral.writeManagementHealth()
        let all = try rows(neutral)
        XCTAssertFalse(all.contains { $0[0] == "No Mac has a management gap or warning." })
        XCTAssertFalse(all.contains { $0[0] == "Macs with a gap or warning" })
    }

    func testASnapshotThatIsNotAListOfComputersWarnsAndSkipsTheSheet() throws {
        let root = GoldenFleetWorkspace.freshRoot()
        roots.append(root)
        let dataDir = root.appendingPathComponent("data", isDirectory: true)
        try GoldenFleetWorkspace.writeSnapshot(
            kind: "computers", dataDir: dataDir, at: GoldenFleetClock.anchorNoon(), rows: fleet)
        let folder = dataDir.appendingPathComponent("computers", isDirectory: true)
        for file in try FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: nil) where file.pathExtension == "json" {
            try Data(#"{"not": "a list"}"#.utf8).write(to: file)
        }
        let lines = LockedLines()
        let dash = CoreDashboard(
            config: try ConfigLoader.loadFromString(""), dataDir: dataDir, workbook: Workbook(),
            onLine: { lines.append($0.text) })
        XCTAssertThrowsError(try dash.writeManagementHealth())
        XCTAssertNil(dash.workbook.sheet(named: "Management Health"))
        XCTAssertEqual(lines.all.filter { $0.hasPrefix("[warn] Management Health:") }, [
            "[warn] Management Health: the computers snapshot could not be read; "
                + "the sheet was skipped."], "\(lines.all)")
    }

    /// A `null` or cut-off computers file takes the loader's failure path, not the non-list one,
    /// and says the same.
    func testANullOrCutOffComputersSnapshotWarnsAndSkipsTheSheetToo() throws {
        for text in ["null", #"[{"general": "#] {
            let root = GoldenFleetWorkspace.freshRoot()
            roots.append(root)
            let dataDir = root.appendingPathComponent("data", isDirectory: true)
            try GoldenFleetWorkspace.writeSnapshot(
                kind: "computers", dataDir: dataDir, at: GoldenFleetClock.anchorNoon(), rows: fleet)
            let folder = dataDir.appendingPathComponent("computers", isDirectory: true)
            for file in try FileManager.default.contentsOfDirectory(
                at: folder, includingPropertiesForKeys: nil) where file.pathExtension == "json" {
                try Data(text.utf8).write(to: file)
            }
            let lines = LockedLines()
            let dash = CoreDashboard(
                config: try ConfigLoader.loadFromString(""), dataDir: dataDir,
                workbook: Workbook(), onLine: { lines.append($0.text) })
            XCTAssertThrowsError(try dash.writeManagementHealth(), text)
            XCTAssertEqual(lines.all.filter { $0.hasPrefix("[warn] Management Health:") }, [
                "[warn] Management Health: the computers snapshot could not be read; "
                    + "the sheet was skipped."], "\(text): \(lines.all)")
        }
    }

    /// With the enrollment list collected the sheet is written from the safety net, so the log
    /// line says that, not that the sheet was skipped.
    func testAnUnreadableComputersSnapshotSaysTheSheetIsWrittenFromTheSafetyNet() throws {
        let seeded = try dashboard(computers: fleet)
        try addSafetyNet(to: seeded, serials: ["SER1", "NEW9"], held: [])
        let folder = seeded.dataDir.appendingPathComponent("computers", isDirectory: true)
        for file in try FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: nil) where file.pathExtension == "json" {
            try Data(#"{"not": "a list"}"#.utf8).write(to: file)
        }
        let lines = LockedLines()
        let dash = CoreDashboard(
            config: try ConfigLoader.loadFromString(""), dataDir: seeded.dataDir,
            workbook: Workbook(), onLine: { lines.append($0.text) })
        try dash.writeManagementHealth()
        XCTAssertNotNil(dash.workbook.sheet(named: "Management Health"))
        XCTAssertEqual(lines.all.filter { $0.hasPrefix("[warn] Management Health:") }, [
            "[warn] Management Health: the computers snapshot could not be read; the sheet "
                + "holds the enrollment safety net only, with no Mac figures."], "\(lines.all)")
    }

    // MARK: - Enrollment safety net

    /// The two safety-net snapshots and the site scope, beside `dashboard`'s computers.
    /// `setupStarted` serials are pushed a day before the snapshots and not in inventory.
    private func addSafetyNet(
        to dash: CoreDashboard, serials: [String], held: [String], setupStarted: [String] = [],
        pushedAt: Date? = nil
    ) throws {
        let anchor = GoldenFleetClock.anchorNoon()
        let stamp = GoldenFleetClock.stamp(anchor)
        let pushed = ISO8601Time.string(pushedAt ?? anchor.addingTimeInterval(-86_400))
        func save(_ kind: String, _ object: [String: Any]) throws {
            let dir = dash.dataDir.appendingPathComponent(kind, isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try JSONSerialization.data(withJSONObject: object)
                .write(to: dir.appendingPathComponent("\(kind)_\(stamp).json"))
        }
        let plain: [[String: Any]] = serials.map {
            ["serialNumber": $0, "model": "MacBook Air (M2, 2022)", "profileStatus": "PUSHED"]
        }
        let setup: [[String: Any]] = setupStarted.map {
            ["serialNumber": $0, "model": "MacBook Air (M2, 2022)", "profileStatus": "PUSHED",
             "profilePushTime": pushed]
        }
        try save(ReportEngine.adeDevicesKind, ["instances": 1, "rows": plain + setup])
        try save(ReportEngine.prestageScopeKind,
                 ["serialsByPrestageId": Dictionary(uniqueKeysWithValues: held.map { ($0, "1") })])
        try SiteScopeRecord(scope: .notApplicable, collectedAt: Date(), profile: "p")
            .save(stateDir: dash.dataDir.appendingPathComponent("state", isDirectory: true))
    }

    func testTheSafetyNetRowsFollowTheExistingRows() throws {
        // One instant for both builds: the header's "Generated:" time is compared too.
        let now = Date()
        let plain = try dashboard(computers: fleet, now: now)
        try plain.writeManagementHealth()
        let before = try rows(plain)

        let dash = try dashboard(computers: fleet, now: now)
        try addSafetyNet(to: dash, serials: ["SER1", "SER2", "NEW9"], held: ["SER1"])
        try dash.writeManagementHealth()
        let all = try rows(dash)
        XCTAssertEqual(Array(all.prefix(before.count)), before, "existing rows do not move")
        XCTAssertEqual(all[before.count][0], "Enrollment safety net")
        XCTAssertEqual(try row(all, "SER2"), [
            0: "SER2", 1: "MacBook Air (M2, 2022)", 2: "PUSHED",
            3: "Enrolled, in no prestage: a wipe will not bring it back under management"])
        XCTAssertNil(all.first { $0[0] == "SER1" }, "held by a prestage")
        XCTAssertEqual(try row(all, "Assigned, never enrolled (Macs)")[1], "1")
        XCTAssertEqual(try row(all, "Enrolled, not on this server's ADE list (Macs)")[1], "2")
    }

    /// A computers snapshot that cannot be read leaves the safety net not judged, never judged
    /// against an empty fleet.
    func testAnUnreadableComputersSnapshotLeavesTheSafetyNetNotJudged() throws {
        let dash = try dashboard(computers: fleet)
        try addSafetyNet(to: dash, serials: ["SER1", "NEW9"], held: [])
        let folder = dash.dataDir.appendingPathComponent("computers", isDirectory: true)
        for file in try FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: nil) where file.pathExtension == "json" {
            try Data(#"{"not": "a list"}"#.utf8).write(to: file)
        }
        try dash.writeManagementHealth()
        let all = try rows(dash)
        XCTAssertTrue(all.contains { $0[0] == "Not judged: inventory could not be read" },
                      "\(all)")
        XCTAssertNil(all.first { $0[0] == "Assigned, never enrolled (Macs)" })
        XCTAssertNil(all.first { $0[0] == "SER1" })
    }

    /// A computers snapshot a read refused (over the size limit) is not an empty fleet: the net
    /// is not judged, never judged against no Macs on the refused file's day.
    func testARefusedComputersSnapshotLeavesTheSafetyNetNotJudged() throws {
        addTeardownBlock { BoundedFile.resetSizeRefusals() }
        let dash = try dashboard(computers: fleet)
        try addSafetyNet(to: dash, serials: ["SER1", "NEW9"], held: [])
        let folder = dash.dataDir.appendingPathComponent("computers", isDirectory: true)
        for file in try FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: nil) where file.pathExtension == "json" {
            let handle = try FileHandle(forWritingTo: file)
            try handle.truncate(atOffset: UInt64(BoundedFile.inventoryLimit + 1))
            try handle.close()
        }
        try dash.writeManagementHealth()
        let all = try rows(dash)
        XCTAssertTrue(all.contains { $0[0] == "Not judged: inventory could not be read" },
                      "\(all)")
        XCTAssertNil(all.first { $0[0] == "Assigned, never enrolled (Macs)" })
    }

    /// A link or a plain file where the computers folder should be is an inventory that was not
    /// read, not one nobody collected.
    func testAnUnusableComputersFolderLeavesTheSafetyNetNotJudged() throws {
        addTeardownBlock { BoundedFile.resetSizeRefusals() }
        let dash = try dashboard(computers: fleet)
        try addSafetyNet(to: dash, serials: ["SER1", "NEW9"], held: [])
        let folder = dash.dataDir.appendingPathComponent("computers", isDirectory: true)
        try FileManager.default.removeItem(at: folder)
        try Data("not a folder".utf8).write(to: folder)
        try dash.writeManagementHealth()
        let all = try rows(dash)
        XCTAssertTrue(all.contains { $0[0] == "Not judged: inventory could not be read" },
                      "\(all)")
        XCTAssertNil(all.first { $0[0] == "Assigned, never enrolled (Macs)" })
    }

    /// Finding B rows follow finding A's under the same headers, with the push date.
    func testFindingBRowsCarryThePushDate() throws {
        let dash = try dashboard(computers: fleet)
        try addSafetyNet(to: dash, serials: ["SER1", "SER2"], held: ["SER1"],
                         setupStarted: ["SETUP1"])
        try dash.writeManagementHealth()
        let all = try rows(dash)
        let header = try XCTUnwrap(all.first { $0[0] == "Serial" })
        XCTAssertEqual(header[4], "Push date")
        let setup = try row(all, "SETUP1")
        XCTAssertEqual(setup[3], EnrollmentSafetyNet.setupStartedTitle)
        XCTAssertEqual(setup[4], ServerHealth.day(
            GoldenFleetClock.anchorNoon().addingTimeInterval(-86_400)))
        XCTAssertNil(try row(all, "SER2")[4], "finding A has no push date")
        XCTAssertLessThan(try XCTUnwrap(all.firstIndex { $0[0] == "SER2" }),
                          try XCTUnwrap(all.firstIndex { $0[0] == "SETUP1" }))
    }

    func testThePushDateIsTheDayOnThisMac() throws {
        for (hour, minute) in [(0, 30), (23, 30)] {
            let dash = try dashboard(computers: fleet, now: GoldenFleetClock.anchorNoon())
            try addSafetyNet(
                to: dash, serials: [], held: [], setupStarted: ["SETUP1"],
                pushedAt: GoldenFleetClock.timestamp(
                    dayOffset: -1, hour: hour, minute: minute,
                    relativeTo: GoldenFleetClock.anchorNoon()))
            try dash.writeManagementHealth()
            XCTAssertEqual(try row(try rows(dash), "SETUP1")[4], day(-1), "\(hour):\(minute)")
        }
    }

    /// No all-clear while the prestage check was not judged: the tab says what it did judge.
    func testNoAllClearWhenThePrestageCheckWasNotJudged() throws {
        let allClear = "No Mac shows an enrollment safety net finding."
        let judged = try dashboard(computers: fleet)
        try addSafetyNet(to: judged, serials: ["SER1"], held: ["SER1"])
        try judged.writeManagementHealth()
        XCTAssertTrue(try rows(judged).contains { $0[0] == allClear }, "both judged, none found")

        let dash = try dashboard(computers: fleet)
        try addSafetyNet(to: dash, serials: ["SER1"], held: ["SER1"])
        try FileManager.default.removeItem(
            at: dash.dataDir.appendingPathComponent(ReportEngine.prestageScopeKind))
        try dash.writeManagementHealth()
        let all = try rows(dash)
        XCTAssertTrue(all.contains { $0[0]?.hasPrefix("Enrolled, in no prestage: ") == true },
                      "\(all)")
        XCTAssertFalse(all.contains { $0[0] == allClear }, "\(all)")
        let noneFound = "Macs that started setup in the last 30 days and have no Jamf Pro "
            + "record: none found"
        XCTAssertTrue(all.contains { $0[0] == noneFound }, "\(all)")
    }

    func testAFleetWithNoComputersStillGetsTheSafetyNetRows() throws {
        let dash = try dashboard(computers: [])
        try addSafetyNet(to: dash, serials: ["NEW9"], held: [])
        try dash.writeManagementHealth()
        let all = try rows(dash)
        XCTAssertTrue(all.contains { $0[0] == "Enrollment safety net" })
        XCTAssertEqual(try row(all, "Assigned, never enrolled (Macs)")[1], "1")
        XCTAssertFalse(all.contains { $0[0] == "Finding" }, "no management summary")
    }

    func testNoADEListLeavesTheTabAsItWas() throws {
        let dash = try dashboard(computers: [])
        XCTAssertThrowsError(try dash.writeManagementHealth())
        XCTAssertNil(dash.workbook.sheet(named: "Management Health"))
    }
}

private final class LockedLines: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []
    func append(_ line: String) { lock.lock(); lines.append(line); lock.unlock() }
    var all: [String] { lock.lock(); defer { lock.unlock() }; return lines }
}
