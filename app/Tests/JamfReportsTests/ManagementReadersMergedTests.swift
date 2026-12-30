import XCTest
@testable import JamfReports

/// The workbook's Management Health tab, the HTML report and the daily summary count each Mac
/// once, through the same merge the Health Audit card reads (`ManagementReport.health`). Every
/// Mac is invented. The fixture has three Macs on five rows:
///
/// - Mac-1 twice, the rows equal: one Mac, expired profile, not user-approved.
/// - Mac-2 twice, the rows differing on user approval: the merge keeps no management facts for
///   a Mac whose sources disagree, so it is in no share. It stays in the managed population, so
///   the toggles show it as "Not reported" and the base is not silently one Mac smaller.
/// - Mac-3 once: a profile good for a year, user-approved.
///
/// Counted per row (the old reader) the same fleet read 4 of 5 expired and 3 of 5 not approved.
final class ManagementReadersMergedTests: XCTestCase {

    private typealias Share = MobileSummary.Share
    private var roots: [URL] = []

    override func tearDown() {
        for root in roots { try? FileManager.default.removeItem(at: root) }
        roots.removeAll()
        super.tearDown()
    }

    // MARK: - Fixtures

    private func iso(days: Double) -> String {
        let noon = Calendar.current.startOfDay(for: Date()).addingTimeInterval(43_200)
        return ISO8601DateFormatter().string(from: noon.addingTimeInterval(days * 86_400))
    }

    private func mac(
        _ id: Int, profile: Int, approved: Bool, serial: String? = nil
    ) -> [String: Any] {
        ["id": String(id),
         "general": ["name": "Mac-\(id)", "managed": true, "lastCheckIn": iso(days: -1),
                     "reportDate": iso(days: -1), "remoteManagement": ["managed": true],
                     "mdmProfileExpiration": iso(days: Double(profile)),
                     "userApprovedMdm": approved] as [String: Any],
         "hardware": ["serialNumber": serial ?? "SER\(id)"],
         "operatingSystem": ["version": "26.0"], "security": ["recoveryLockEnabled": true]]
    }

    private var twiceWithEqualFacts: [[String: Any]] {
        [mac(1, profile: -5, approved: false), mac(1, profile: -5, approved: false)]
    }

    private var twiceWithDifferingFacts: [[String: Any]] {
        [mac(2, profile: -5, approved: true), mac(2, profile: -5, approved: false)]
    }

    private var fleet: [[String: Any]] {
        twiceWithEqualFacts + twiceWithDifferingFacts + [mac(3, profile: 400, approved: true)]
    }

    private func dataDir(
        _ computers: [[String: Any]], compliance: [[String: Any]]? = nil, folder: String = "data"
    ) throws -> URL {
        let root = GoldenFleetWorkspace.freshRoot()
        roots.append(root)
        let dir = root.appendingPathComponent(folder, isDirectory: true)
        try GoldenFleetWorkspace.writeSnapshot(
            kind: "computers", dataDir: dir, at: GoldenFleetClock.anchorNoon(), rows: computers)
        if let compliance {
            try GoldenFleetWorkspace.writeSnapshot(
                kind: "device-compliance", dataDir: dir, at: GoldenFleetClock.anchorNoon(),
                rows: compliance)
        }
        return dir
    }

    private func figure(
        _ health: ManagementHealth?, _ finding: ManagementHealth.Finding
    ) throws -> (count: Int, evaluated: Int) {
        let figure = try XCTUnwrap(health?.figures[finding], "no figure for \(finding)")
        return (figure.count, figure.evaluated)
    }

    // MARK: - The one merge

    func testTwoRowsWithEqualFactsAreOneMac() throws {
        let health = ManagementReport.health(
            computers: twiceWithEqualFacts + [mac(3, profile: 400, approved: true)],
            compliance: [], complianceDate: nil, rule: StaleRule(days: 30), warningDays: 90,
            now: Date(), sections: .empty,
            diskLevels: .defaults, onLine: nil)
        XCTAssertEqual(health?.managedCount, 2)
        let expired = try figure(health, .profileExpired)
        XCTAssertEqual(expired.count, 1)
        XCTAssertEqual(expired.evaluated, 2)
    }

    /// Three rows of one Mac, one of which disagrees about user approval: the Mac keeps no
    /// management facts whichever row comes first, so it is in no share. A third row that agrees
    /// with the second must not bring that answer back.
    func testAMacWhoseThreeRowsDisagreeIsInNoShareInAnyOrder() throws {
        let orders: [[Bool]] = [[false, true, true], [true, false, true], [true, true, false]]
        for order in orders {
            let rows = order.map { mac(1, profile: -5, approved: $0) }
                + [mac(3, profile: 400, approved: true)]
            let health = ManagementReport.health(
                computers: rows, compliance: [], complianceDate: nil, rule: StaleRule(days: 30),
                warningDays: 90, now: Date(), sections: .empty, diskLevels: .defaults,
                onLine: nil)
            XCTAssertEqual(health?.managedCount, 2, "\(order)")
            let expired = try figure(health, .profileExpired)
            XCTAssertEqual(expired.count, 0, "\(order): the Mac's facts are not kept")
            XCTAssertEqual(expired.evaluated, 1, "\(order)")
            XCTAssertEqual(try figure(health, .notUserApproved).evaluated, 1, "\(order)")
        }
    }

    // MARK: - The workbook

    private func sheet(_ dataDir: URL) throws -> [[Int: String]] {
        let dash = CoreDashboard(
            config: try ConfigLoader.loadFromString(""), dataDir: dataDir, workbook: Workbook(),
            now: Date())
        try dash.writeManagementHealth()
        let cells = try XCTUnwrap(dash.workbook.sheet(named: "Management Health")?.dedupedCells)
        func text(_ value: CellValue) -> String {
            switch value {
            case .string(let s): s
            case .int(let i): String(i)
            case .double(let d): String(d)
            case .bool(let b): String(b)
            case .blank: ""
            }
        }
        return Dictionary(grouping: cells, by: \.row).sorted { $0.key < $1.key }
            .map { Dictionary(uniqueKeysWithValues: $0.value.map { ($0.col, text($0.value)) }) }
    }

    func testTheWorkbookCountsEachMacOnceAndShowsTheOneItCannotJudgeAsNotReported() throws {
        let all = try sheet(try dataDir(fleet))
        func row(_ label: String) throws -> [Int: String] {
            try XCTUnwrap(all.first { $0[0] == label }, "no row \(label)")
        }
        // Mac-1 is expired and Mac-3 is not: 1 of the 2 Macs whose facts the merge kept.
        XCTAssertEqual(try row("MDM profile expired"),
                       [0: "MDM profile expired", 1: "1", 2: "2", 3: "Gap"])
        XCTAssertEqual(try row("MDM not user-approved"),
                       [0: "MDM not user-approved", 1: "1", 2: "2", 3: "Gap"])
        // Recovery Lock is on for Mac-1 and Mac-3; Mac-2's rows disagree, so it is "Not reported".
        XCTAssertEqual(try row("Recovery Lock"), [0: "Recovery Lock", 1: "2", 2: "0", 3: "1"])
    }

    func testTheWorkbookFiguresDoNotMoveWithoutADuplicate() throws {
        let one = [mac(1, profile: -5, approved: false), mac(3, profile: 400, approved: true)]
        let all = try sheet(try dataDir(one))
        XCTAssertEqual(all.first { $0[0] == "MDM profile expired" },
                       [0: "MDM profile expired", 1: "1", 2: "2", 3: "Gap"])
        XCTAssertEqual(all.first { $0[0] == "Recovery Lock" },
                       [0: "Recovery Lock", 1: "2", 2: "0", 3: "0"])
    }

    // MARK: - The HTML report

    private func inputs(_ dataDir: URL) throws -> (HtmlReport, HtmlReport.Inputs) {
        let report = HtmlReport(config: try ConfigLoader.loadFromString(""), dataDir: dataDir)
        return (report, report.loadInputs(for: Set(SectionID.allCases)))
    }

    func testTheHtmlReportCountsEachMacOnce() throws {
        let pair = try inputs(try dataDir(fleet, folder: "jamf-cli-data"))
        let health = pair.1.management
        let expired = try figure(health, .profileExpired)
        XCTAssertEqual(expired.count, 1)
        XCTAssertEqual(expired.evaluated, 2)
        XCTAssertEqual(health?.managedCount, 3, "Mac-2 is still a managed Mac in the base")
        let lines = pair.0.attentionItems(pair.1, shown: []).map(\.text)
        XCTAssertTrue(lines.contains(
            "1 Mac has an expired MDM profile and is leaving management."), "\(lines)")
        // The intervention rows find the merged record: Mac-1's two rows are one row on the list
        // and carry the finding, Mac-2's disagreeing rows carry none.
        let macs = pair.0.interventionMacs(
            pair.1.computers, now: Date(),
            interventions: pair.1.interventions)
        let reasons = Dictionary(grouping: macs, by: { pair.0.inventoryName($0.item) })
            .mapValues { $0.map(\.reason) }
        let reason = "MDM profile expired; MDM not user-approved"
        XCTAssertEqual(reasons["Mac-1"], [reason])
        XCTAssertNil(reasons["Mac-2"])
    }

    /// A re-enrolled Mac: one serial on two Jamf records stays two Macs, as on the card. The
    /// finding is on the second, whose record id gains a `#` suffix, so the list must find it by
    /// Jamf ID and not by that id.
    func testTheHtmlListKeepsAMacWhoseSerialAnotherJamfRecordAlsoHolds() throws {
        let rows = [mac(10, profile: 400, approved: true, serial: "SERX"),
                    mac(11, profile: -5, approved: true, serial: "SERX")]
        let pair = try inputs(try dataDir(rows, folder: "jamf-cli-data"))
        let health = pair.1.management
        XCTAssertEqual(health?.managedCount, 2, "two Jamf records are two Macs")
        XCTAssertEqual(try figure(health, .profileExpired).count, 1)
        let macs = pair.0.interventionMacs(
            pair.1.computers, now: Date(),
            interventions: pair.1.interventions)
        let reasons = Dictionary(grouping: macs, by: { pair.0.inventoryName($0.item) })
            .mapValues { $0.map(\.reason) }
        XCTAssertEqual(reasons["Mac-11"], ["MDM profile expired"], "\(reasons)")
        XCTAssertNil(reasons["Mac-10"])
    }

    /// Two Macs on one Jamf ID with different serials (a hand-edited file) are two Macs, as on
    /// the card. The finding is one Mac's, so the list gives it to that Mac and not to both.
    func testTwoMacsOnOneJamfIDKeepTheirOwnFindingsOnTheList() throws {
        let rows = [mac(20, profile: -5, approved: true, serial: "SERA"),
                    mac(20, profile: 400, approved: true, serial: "SERB")]
        let pair = try inputs(try dataDir(rows, folder: "jamf-cli-data"))
        let health = pair.1.management
        XCTAssertEqual(health?.managedCount, 2, "two serials are two Macs")
        XCTAssertEqual(try figure(health, .profileExpired).count, 1)
        let macs = pair.0.interventionMacs(
            pair.1.computers, now: Date(),
            interventions: pair.1.interventions)
        XCTAssertEqual(macs.map { pair.0.inventorySerial($0.item) }, ["SERA"])
    }

    /// A row with no Jamf ID that the merge joined to a row with one (same serial) is that Mac's
    /// row: its finding is found by the row's own key, not by a Jamf ID it does not carry, so
    /// the Mac is listed whichever of its rows is kept and whichever comes first.
    func testARowWithNoJamfIDJoinedByItsSerialKeepsTheMacsFinding() throws {
        func row(checkedIn days: Double, withID: Bool) -> [String: Any] {
            var row = mac(40, profile: -5, approved: true, serial: "SERQ")
            if !withID { row.removeValue(forKey: "id") }
            var general = row["general"] as? [String: Any] ?? [:]
            general["lastCheckIn"] = iso(days: days)
            general["reportDate"] = iso(days: days)
            general["name"] = days == -1 ? "Mac-40 (newest)" : "Mac-40"
            row["general"] = general
            return row
        }
        for identifiedIsNewest in [false, true] {
            let pairOfRows = [row(checkedIn: identifiedIsNewest ? -1 : -3, withID: true),
                              row(checkedIn: identifiedIsNewest ? -3 : -1, withID: false)]
            for order in [pairOfRows, pairOfRows.reversed()] {
                let pair = try inputs(try dataDir(
                    order + [mac(41, profile: 400, approved: true)], folder: "jamf-cli-data"))
                XCTAssertEqual(pair.1.management?.managedCount, 2, "one Mac on two rows")
                let macs = pair.0.interventionMacs(
                    pair.1.computers, now: Date(), interventions: pair.1.interventions)
                // The row listed is the one that checked in last, with its Mac's finding.
                XCTAssertEqual(
                    macs.map { pair.0.inventoryName($0.item) }, ["Mac-40 (newest)"],
                    "identified row newest: \(identifiedIsNewest)")
                XCTAssertEqual(macs.map(\.reason), ["MDM profile expired"])
            }
        }
    }

    /// A stale Mac listed twice is one row on the list, with no management finding to tie it.
    func testAStaleMacOnTwoRowsIsOneRowOnTheList() throws {
        func stale(_ id: Int) -> [String: Any] {
            var row = mac(id, profile: 400, approved: true)
            var general = row["general"] as? [String: Any] ?? [:]
            general["lastCheckIn"] = iso(days: -90)
            general["reportDate"] = iso(days: -90)
            row["general"] = general
            return row
        }
        let pair = try inputs(
            try dataDir([stale(30), stale(30), stale(31)], folder: "jamf-cli-data"))
        let macs = pair.0.interventionMacs(
            pair.1.computers, now: Date(), interventions: pair.1.interventions)
        XCTAssertEqual(macs.map { pair.0.inventoryName($0.item) }.sorted(), ["Mac-30", "Mac-31"])
        XCTAssertEqual(pair.1.staleMacCount, 2, "the sentence counts the Macs the list holds")
        XCTAssertEqual(
            pair.1.contactGapCounts.values.reduce(0, +), macs.filter { $0.gap != nil }.count)
    }

    /// Of two rows of one Mac the list keeps the one that dates its check-in over one with no
    /// dates, whichever comes first, as the workbook's Check-in Health list does
    /// (`ContactGapReportsTests`): both ask `Interventions.onePerMac` for the row each ages from
    /// its own dates under the report's stale rule.
    func testTheListKeepsTheDatedRowOverAnUndatedRowOfAMacOnTwoRows() throws {
        func row(_ name: String, dated: Bool) -> [String: Any] {
            var row = mac(50, profile: -5, approved: true, serial: "SERU")
            var general = row["general"] as? [String: Any] ?? [:]
            general["name"] = name
            if dated {
                general["lastCheckIn"] = iso(days: -40)
                general["reportDate"] = iso(days: -40)
            } else {
                general.removeValue(forKey: "lastCheckIn")
                general.removeValue(forKey: "reportDate")
            }
            row["general"] = general
            return row
        }
        let pairOfRows = [row("Mac-50 (dated)", dated: true), row("Mac-50 (undated)", dated: false)]
        for order in [pairOfRows, pairOfRows.reversed()] {
            let pair = try inputs(try dataDir(
                order + [mac(51, profile: 400, approved: true)], folder: "jamf-cli-data"))
            let macs = pair.0.interventionMacs(
                pair.1.computers, now: Date(), interventions: pair.1.interventions)
            XCTAssertEqual(
                macs.map { pair.0.inventoryName($0.item) }, ["Mac-50 (dated)"],
                "dated first: \(order.first.map { pair.0.inventoryName($0) } ?? "")")
        }
    }

    // MARK: - The snapshot instant and the rows left out

    /// The rows age against the caller's `now`: a Mac that last checked in a day before the
    /// real clock has been silent 41 days at a `now` 40 days on, so its expiring profile
    /// counts under "stale", not "still checks in".
    func testTheRowsAgeAgainstTheCallersNow() throws {
        let later = Date().addingTimeInterval(40 * 86_400)
        let health = ManagementReport.health(
            computers: [mac(1, profile: 60, approved: true)], compliance: [],
            complianceDate: nil, rule: StaleRule(days: 30),
            warningDays: 90, now: later, sections: .empty, diskLevels: .defaults, onLine: nil)
        XCTAssertEqual(try figure(health, .profileExpiringStale).count, 1)
        XCTAssertEqual(try figure(health, .profileExpiringCheckingIn).count, 0)
    }

    /// A Mac the `computers` row last saw 40 days ago and `device-compliance` saw 3 days ago. A
    /// row as jamf-cli writes it has `last_contact` beside its count: the merge keeps the later
    /// date and the Mac is aged from it, so its expiring profile is under "still checking in" in
    /// the workbook and in the HTML report. A row with a count and no date (jamf-cli writes
    /// none) leaves the older check-in: stale in both, as Devices judges it.
    func testTheWorkbookDatesTheComplianceCountAsTheReportDoes() throws {
        var row = mac(1, profile: 60, approved: true)
        var general = row["general"] as? [String: Any] ?? [:]
        general["lastCheckIn"] = iso(days: -40)
        general["reportDate"] = iso(days: -40)
        row["general"] = general
        var written = complianceRow(1, lastContact: iso(days: -3), managed: true)
        written["days_since_contact"] = 3
        var countOnly = written
        countOnly["last_contact"] = nil
        let rows = [row, mac(2, profile: 400, approved: true)]

        for (label, compliance, checkingIn, stale)
            in [("as written", written, 1, 0), ("count only", countOnly, 0, 1)] {
            let all = try sheet(try dataDir(rows, compliance: [compliance]))
            func workbook(_ title: String) -> String? {
                all.first { $0[0] == title }?[1]
            }
            let pair = try inputs(
                try dataDir(rows, compliance: [compliance], folder: "jamf-cli-data"))
            XCTAssertEqual(
                try figure(pair.1.management, .profileExpiringCheckingIn).count, checkingIn,
                "the HTML report, \(label)")
            XCTAssertEqual(try figure(pair.1.management, .profileExpiringStale).count, stale,
                           "the HTML report, \(label)")
            XCTAssertEqual(workbook("MDM profile expiring, still checking in"),
                           String(checkingIn), "the workbook, \(label)")
            XCTAssertEqual(workbook("MDM profile expiring, also stale"), String(stale),
                           "the workbook, \(label)")
        }
    }

    /// Two Macs on one serial and a row that fits both: a serial held by two Jamf records and a
    /// name neither carries.
    private var rowsWithOneThatFitsTwoMacs: [[String: Any]] {
        let both = [mac(10, profile: 400, approved: true, serial: "SERX"),
                    mac(11, profile: 400, approved: true, serial: "SERX")]
        var stray = mac(12, profile: 400, approved: true, serial: "SERX")
        stray["id"] = nil
        var general = stray["general"] as? [String: Any] ?? [:]
        general["name"] = "Another name"
        stray["general"] = general
        return both + [stray]
    }

    private final class RunLog: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [CLIBridge.LogLine] = []
        func add(_ line: CLIBridge.LogLine) { lock.withLock { stored.append(line) } }
        var all: [CLIBridge.LogLine] { lock.withLock { stored } }
    }

    /// A row that fits two Macs is left out, and the app log and the run's log both say how
    /// many, as a count and without naming a Mac.
    func testARowThatFitsTwoMacsIsLeftOutAndCounted() {
        let run = RunLog()
        let records = ManagementReport.merged(
            computers: rowsWithOneThatFitsTwoMacs, compliance: [], complianceDate: nil,
            now: Date(), onLine: { run.add($0) }).records
        XCTAssertEqual(records.count, 2)
        let line = LogBuffer.shared.snapshot(minLevel: .notice, limit: 50).first {
            $0.message.hasPrefix("management health: ")
        }?.message
        XCTAssertTrue(line?.contains("left out 1 row") == true, "\(line ?? "no log line")")
        XCTAssertFalse(line?.contains("Another name") == true)
        let runLine = run.all.first
        XCTAssertEqual(run.all.count, 1)
        XCTAssertEqual(runLine?.level, .warn)
        XCTAssertTrue(runLine?.text.hasPrefix("[warn] Management Health: ") == true)
        XCTAssertTrue(runLine?.text.contains("left out 1 row") == true, "\(run.all)")
        XCTAssertFalse(runLine?.text.contains("Another name") == true)
    }

    /// The daily summary's builder gets the run's log too, so a collect says the count.
    func testTheSummaryBuilderSaysHowManyRowsItLeftOut() throws {
        let dir = try dataDir(rowsWithOneThatFitsTwoMacs)
        let run = RunLog()
        _ = ReportEngine.managementSummaryFigures(
            dataDir: dir, thresholds: ThresholdsConfig(), landed: ["computers"],
            maxCacheAgeHours: 0, now: Date(), onLine: { run.add($0) })
        XCTAssertEqual(run.all.count, 1, "\(run.all)")
        XCTAssertTrue(run.all.first?.text.contains("left out 1 row") == true, "\(run.all)")
    }

    /// Each place a report counts the Macs passes the run's log, so none counts them silently:
    /// the workbook, the HTML report and the summary's own reader, and the one finalize call that
    /// runs the last. The parameter has no default (a missing argument does not compile); this
    /// names the calls so a new one is listed here too.
    func testEveryCallOfTheReadersPassesTheRunLog() throws {
        let sources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/JamfReports", isDirectory: true)
        let walker = try XCTUnwrap(FileManager.default.enumerator(atPath: sources.path))
        var calls = [
            "ManagementReport.health(": 0, "ManagementReport.merged(": 0,
            "managementSummaryFigures(": 0,
        ]
        for case let relative as String in walker where relative.hasSuffix(".swift") {
            let text = try String(
                contentsOf: sources.appendingPathComponent(relative), encoding: .utf8)
            for name in calls.keys {
                var rest = Substring(text)
                while let start = rest.range(of: name) {
                    // The declaration is not a call.
                    let declaration = rest[..<start.lowerBound].hasSuffix("func ")
                    let call = rest[start.upperBound...].prefix(600)
                    if !declaration {
                        calls[name, default: 0] += 1
                        // A health call on already merged Macs has nothing to log.
                        let merged = call.drop { $0.isWhitespace }.hasPrefix("merged:")
                        XCTAssertTrue(
                            merged || call.contains("onLine: "),
                            "\(relative) calls \(name) with no log")
                    }
                    rest = rest[start.upperBound...]
                }
            }
        }
        XCTAssertEqual(calls["ManagementReport.health("], 3, "the workbook, HTML report, summary")
        XCTAssertEqual(
            calls["ManagementReport.merged("], 2,
            "the HTML report, and the workbook's contact list (the Management Health tab says "
                + "what the merge left out)")
        XCTAssertEqual(calls["managementSummaryFigures("], 1, "the finalize call")
    }

    // MARK: - The daily summary

    func testTheSummaryCountsEachMacOnceOverTheMacsWhoseFactsTheMergeKept() throws {
        let dir = try dataDir(fleet)
        let figures = ReportEngine.managementSummaryFigures(
            dataDir: dir, thresholds: ThresholdsConfig(), landed: ["computers"],
            maxCacheAgeHours: 0, now: Date(), onLine: nil)
        let management = try XCTUnwrap(figures?.management)
        XCTAssertEqual(management.mdmProfileNotExpired, Share(met: 1, of: 2))
        XCTAssertEqual(management.userApprovedMdm, Share(met: 1, of: 2))
    }

    // MARK: - The device-compliance snapshot

    /// A Mac the `computers` snapshot has no check-in or inventory for (a blank report date and
    /// OS version), managed, with an expired profile. Alone it has no Jamf binary, so it is
    /// outside the managed population.
    private func neverInventoriedMac(_ id: Int) -> [String: Any] {
        var row = mac(id, profile: -5, approved: true)
        var general = row["general"] as? [String: Any] ?? [:]
        general["lastCheckIn"] = NSNull()
        general["reportDate"] = NSNull()
        row["general"] = general
        row["operatingSystem"] = ["version": NSNull()]
        return row
    }

    private func complianceRow(
        _ id: Int, lastContact: String? = nil, managed: Bool? = nil
    ) -> [String: Any] {
        var row: [String: Any] = ["id": String(id), "name": "Mac-\(id)", "serial": "SER\(id)"]
        if let lastContact { row["last_contact"] = lastContact }
        if let managed { row["managed"] = managed }
        return row
    }

    private func cardHealth(
        _ rows: [[String: Any]], compliance: [[String: Any]], now: Date
    ) -> ManagementHealth {
        ManagementHealth(
            records: DeviceInventoryService.records(
                computerRows: rows, complianceRows: compliance, snapshotDate: now).records,
            rule: StaleRule(days: 30), warningDays: 90, now: now, sections: .empty,
            diskLevels: .defaults)
    }

    /// A Mac the `computers` row has no check-in for and the `device-compliance` row dates is a
    /// Mac with the Jamf binary on the card, and so in the three readers' population: the
    /// workbook, the HTML report and the summary all read the compliance snapshot the card merges.
    func testAMacOnlyTheComplianceSnapshotDatesIsCountedAsOnTheCard() throws {
        let rows = [mac(1, profile: 400, approved: true), neverInventoriedMac(9)]
        let compliance = [complianceRow(9, lastContact: iso(days: -1), managed: true)]
        let alone = cardHealth(rows, compliance: [], now: Date())
        let card = cardHealth(rows, compliance: compliance, now: Date())
        XCTAssertEqual(alone.managedCount, 1, "with no dates for it the Mac has no Jamf binary")
        XCTAssertEqual(card.managedCount, 2, "the card dates it from the compliance row")
        let dir = try dataDir(rows, compliance: compliance)

        let all = try sheet(dir)
        XCTAssertEqual(all.first { $0[0] == "MDM profile expired" },
                       [0: "MDM profile expired", 1: "1", 2: "2", 3: "Gap"], "the workbook")
        let pair = try inputs(try dataDir(rows, compliance: compliance, folder: "jamf-cli-data"))
        XCTAssertEqual(pair.1.management?.managedCount, 2, "the HTML report")
        XCTAssertEqual(try figure(pair.1.management, .profileExpired).evaluated, 2)
        let figures = ReportEngine.managementSummaryFigures(
            dataDir: dir, thresholds: ThresholdsConfig(), landed: ["computers"],
            maxCacheAgeHours: 0, now: Date(), onLine: nil)
        XCTAssertEqual(
            figures?.management?.mdmProfileNotExpired, Share(met: 1, of: 2), "the summary")
        let onCard = ManagementSummary(
            health: cardHealth(rows, compliance: compliance, now: Date()))
        XCTAssertEqual(onCard?.mdmProfileNotExpired, Share(met: 1, of: 2), "the card")
    }

    /// The merge also takes the managed flag from the compliance row where the `computers` row
    /// has none, so a Mac the `computers` snapshot leaves unflagged and the report calls
    /// unmanaged is outside the population, as on the card.
    func testAMacTheComplianceSnapshotCallsUnmanagedIsLeftOutAsOnTheCard() throws {
        func unflagged(_ id: Int) -> [String: Any] {
            var row = mac(id, profile: -5, approved: true)
            var general = row["general"] as? [String: Any] ?? [:]
            general["managed"] = nil
            general["remoteManagement"] = nil
            row["general"] = general
            return row
        }
        let rows = [mac(1, profile: 400, approved: true), unflagged(8)]
        let compliance = [complianceRow(8, lastContact: iso(days: -1), managed: false)]
        XCTAssertEqual(cardHealth(rows, compliance: [], now: Date()).managedCount, 2)
        XCTAssertEqual(cardHealth(rows, compliance: compliance, now: Date()).managedCount, 1)
        let figures = ReportEngine.managementSummaryFigures(
            dataDir: try dataDir(rows, compliance: compliance), thresholds: ThresholdsConfig(),
            landed: ["computers"], maxCacheAgeHours: 0, now: Date(), onLine: nil)
        XCTAssertEqual(figures?.management?.mdmProfileNotExpired, Share(met: 1, of: 1))
    }

    /// A Mac only the compliance snapshot lists is not one of the `computers` Macs the shares
    /// count: it has no management fields, and counted it would only add to the Macs not
    /// evaluated. The card's list keeps it, the readers do not.
    func testAMacOnlyTheComplianceSnapshotListsIsNotCounted() throws {
        let rows = [mac(1, profile: 400, approved: true)]
        let compliance = [complianceRow(77, lastContact: iso(days: -1), managed: true)]
        XCTAssertEqual(cardHealth(rows, compliance: compliance, now: Date()).managedCount, 2)
        let pair = try inputs(try dataDir(rows, compliance: compliance, folder: "jamf-cli-data"))
        XCTAssertEqual(pair.1.management?.managedCount, 1)
        let all = try sheet(try dataDir(rows, compliance: compliance))
        XCTAssertEqual(all.first { $0[0] == "MDM profile expired" },
                       [0: "MDM profile expired", 1: "0", 2: "1", 3: "Gap"])
    }

    /// A `device-compliance` snapshot that is there and does not read as a list leaves the
    /// count to the `computers` snapshot alone, and the run's log says so.
    func testAComplianceSnapshotThatDoesNotReadIsSaidAndTheCountStands() throws {
        let rows = [mac(1, profile: 400, approved: true), neverInventoriedMac(9)]
        let dir = try dataDir(rows, compliance: [])
        let folder = dir.appendingPathComponent("device-compliance", isDirectory: true)
        let file = try XCTUnwrap(
            try FileManager.default.contentsOfDirectory(atPath: folder.path)
                .first { $0.hasSuffix(".json") })
        try Data("not json".utf8).write(to: folder.appendingPathComponent(file))
        let run = RunLog()
        let figures = ReportEngine.managementSummaryFigures(
            dataDir: dir, thresholds: ThresholdsConfig(), landed: ["computers"],
            maxCacheAgeHours: 0, now: Date(), onLine: { run.add($0) })
        XCTAssertEqual(figures?.management?.mdmProfileNotExpired, Share(met: 1, of: 1))
        XCTAssertEqual(run.all.map(\.text), [
            "[warn] Management Health: the device-compliance snapshot could not be read; "
                + "the Macs are counted from the computers snapshot alone.",
        ])
    }

    /// The workbook's reader says an unreadable `device-compliance` snapshot in the run's log.
    func testTheWorkbookSaysAnUnreadableComplianceSnapshot() throws {
        let dir = try dataDir([mac(1, profile: 400, approved: true)], compliance: [])
        let folder = dir.appendingPathComponent("device-compliance", isDirectory: true)
        let file = folder.appendingPathComponent(try XCTUnwrap(
            try FileManager.default.contentsOfDirectory(atPath: folder.path)
                .first { $0.hasSuffix(".json") }))
        try Data("not json".utf8).write(to: file)
        let run = RunLog()
        let dash = CoreDashboard(
            config: try ConfigLoader.loadFromString(""), dataDir: dir, workbook: Workbook(),
            onLine: { run.add($0) }, now: Date())
        try dash.writeManagementHealth()
        XCTAssertEqual(run.all.map(\.text), [
            "[warn] Management Health: the device-compliance snapshot could not be read; "
                + "the Macs are counted from the computers snapshot alone.",
        ])
    }

    /// An unreadable `device-compliance` snapshot is said once by the workbook: Check-in Health
    /// reads the same newest file as a typed list, so it throws before its second reader of the
    /// management rows runs, and the Management Health sheet's line is the only one.
    func testAnUnreadableComplianceSnapshotIsSaidOnceAndCheckInHealthThrows() throws {
        let dir = try dataDir([mac(1, profile: 400, approved: true)], compliance: [])
        let folder = dir.appendingPathComponent("device-compliance", isDirectory: true)
        let file = folder.appendingPathComponent(try XCTUnwrap(
            try FileManager.default.contentsOfDirectory(atPath: folder.path)
                .first { $0.hasSuffix(".json") }))
        try Data("not json".utf8).write(to: file)
        let run = RunLog()
        let dash = CoreDashboard(
            config: try ConfigLoader.loadFromString(""), dataDir: dir, workbook: Workbook(),
            onLine: { run.add($0) }, now: Date())
        try dash.writeManagementHealth()
        XCTAssertThrowsError(try dash.writeCheckinHealth()) { error in
            guard case CoreDashboardError.noCachedData = error else {
                return XCTFail("expected noCachedData, got \(error)")
            }
        }
        XCTAssertEqual(
            run.all.map(\.text).filter { $0.contains("device-compliance snapshot") }.count, 1,
            "\(run.all.map(\.text))")
    }

    /// The HTML report's reader says an unreadable `device-compliance` snapshot in the run's log
    /// as the other two do, and reads a `results` envelope as they do.
    func testTheHtmlReaderSaysAnUnreadableComplianceSnapshotAndReadsAnEnvelope() throws {
        let rows = [mac(1, profile: 400, approved: true)]
        let dir = try dataDir(rows, compliance: [complianceRow(1, lastContact: iso(days: -1))])
        let folder = dir.appendingPathComponent("device-compliance", isDirectory: true)
        let file = folder.appendingPathComponent(try XCTUnwrap(
            try FileManager.default.contentsOfDirectory(atPath: folder.path)
                .first { $0.hasSuffix(".json") }))
        let envelope = try JSONSerialization.data(
            withJSONObject: ["results": [complianceRow(1, lastContact: iso(days: -1))]])
        try envelope.write(to: file)
        let report = HtmlReport(config: try ConfigLoader.loadFromString(""), dataDir: dir)
        XCTAssertEqual(
            report.loadInputs(for: Set(SectionID.allCases)).deviceCompliance.count, 1,
            "a results envelope is a list")
        try Data("not json".utf8).write(to: file)
        let run = RunLog()
        var logged = HtmlReport(config: try ConfigLoader.loadFromString(""), dataDir: dir)
        logged.onLine = { run.add($0) }
        XCTAssertEqual(logged.loadInputs(for: Set(SectionID.allCases)).deviceCompliance.count, 0)
        XCTAssertEqual(run.all.map(\.text), [
            "[warn] Management Health: the device-compliance snapshot could not be read; "
                + "the Macs are counted from the computers snapshot alone.",
        ])
    }

    // MARK: - One compliance snapshot

    /// The two spellings and both layouts a compliance snapshot can be saved under, newest
    /// first by filename stamp: `older` is at `dayOffset` -1 days, `newer` today.
    private func complianceDir(
        older: [[String: Any]], newer: [[String: Any]], newerSpelling: String = "device_compliance"
    ) throws -> URL {
        let rows = [mac(1, profile: 400, approved: true), neverInventoriedMac(9)]
        let dir = try dataDir(rows)
        let today = GoldenFleetClock.anchorNoon()
        let yesterday = GoldenFleetClock.timestamp(
            dayOffset: -1, hour: 12, minute: 0, relativeTo: today)
        try GoldenFleetWorkspace.writeSnapshot(
            kind: "device-compliance", dataDir: dir, at: yesterday, rows: older)
        try GoldenFleetWorkspace.writeSnapshot(
            kind: newerSpelling, dataDir: dir, at: today, rows: newer)
        return dir
    }

    /// The workbook, the HTML report and the daily summary choose the newest compliance snapshot
    /// the same way: newest by stamp across both spellings, and an empty newest list is the
    /// answer, not a reason to read an older one. Mac 9 is dated only by the older snapshot, so
    /// none of the three completes it.
    func testAnEmptyNewestComplianceSnapshotIsTheAnswerInEveryReader() throws {
        let dating = [complianceRow(9, lastContact: iso(days: -1), managed: true)]
        let dir = try complianceDir(older: dating, newer: [])

        let all = try sheet(dir)
        XCTAssertEqual(all.first { $0[0] == "MDM profile expired" },
                       [0: "MDM profile expired", 1: "0", 2: "1", 3: "Gap"], "the workbook")
        let pair = try inputs(dir)
        XCTAssertEqual(pair.1.deviceCompliance.count, 0, "the HTML report reads the empty list")
        XCTAssertEqual(pair.1.management?.managedCount, 1, "the HTML report")
        let figures = ReportEngine.managementSummaryFigures(
            dataDir: dir, thresholds: ThresholdsConfig(), landed: ["computers"],
            maxCacheAgeHours: 0, now: Date(), onLine: nil)
        XCTAssertEqual(
            figures?.management?.mdmProfileNotExpired, Share(met: 1, of: 1), "the summary")
    }

    /// The other way round: the newest snapshot dates Mac 9 and the older one, in the other
    /// spelling, does not; every reader completes it.
    func testTheNewestComplianceSnapshotOfEitherSpellingCompletesTheMacsInEveryReader() throws {
        let dating = [complianceRow(9, lastContact: iso(days: -1), managed: true)]
        let dir = try complianceDir(older: [], newer: dating)

        let all = try sheet(dir)
        XCTAssertEqual(all.first { $0[0] == "MDM profile expired" },
                       [0: "MDM profile expired", 1: "1", 2: "2", 3: "Gap"], "the workbook")
        XCTAssertEqual(try inputs(dir).1.management?.managedCount, 2, "the HTML report")
        let figures = ReportEngine.managementSummaryFigures(
            dataDir: dir, thresholds: ThresholdsConfig(), landed: ["computers"],
            maxCacheAgeHours: 0, now: Date(), onLine: nil)
        XCTAssertEqual(
            figures?.management?.mdmProfileNotExpired, Share(met: 1, of: 2), "the summary")
    }

    /// A flat `<kind>_<stamp>.json` file beside the data folder is a compliance snapshot too, as
    /// the workbook and the HTML report read it; the summary reads it and applies the age rule to
    /// the file it chose: past the limit it counts the Macs from `computers` alone.
    func testTheSummaryReadsAFlatComplianceSnapshotUnderTheAgeRule() throws {
        let rows = [mac(1, profile: 400, approved: true), neverInventoriedMac(9)]
        let dir = try dataDir(rows)
        let threeDaysAgo = GoldenFleetClock.timestamp(
            dayOffset: -3, hour: 12, minute: 0, relativeTo: GoldenFleetClock.anchorNoon())
        try GoldenFleetWorkspace.writeJSON(
            [complianceRow(9, lastContact: iso(days: -4), managed: true)],
            to: dir.appendingPathComponent(
                "device-compliance_\(GoldenFleetClock.stamp(threeDaysAgo)).json"))
        func summary(limit: Int) -> Share? {
            ReportEngine.managementSummaryFigures(
                dataDir: dir, thresholds: ThresholdsConfig(), landed: ["computers"],
                maxCacheAgeHours: limit, now: Date(), onLine: nil)?.management?
                .mdmProfileNotExpired
        }
        XCTAssertEqual(summary(limit: 0), Share(met: 1, of: 2), "no limit reads the flat file")
        XCTAssertEqual(summary(limit: 24), Share(met: 1, of: 1), "past the limit it is not read")
        XCTAssertEqual(try inputs(dir).1.management?.managedCount, 2, "the HTML report")
    }

    /// A newest compliance snapshot a read refuses is not "no cached data": the workbook says
    /// so in the run's log, as the HTML report and the summary do, and counts the Macs from
    /// `computers` alone.
    func testTheWorkbookSaysAComplianceSnapshotTheReadRefused() throws {
        try XCTSkipIf(getuid() == 0, "mode 0 does not stop root")
        let rows = [mac(1, profile: 400, approved: true), neverInventoriedMac(9)]
        let dir = try dataDir(
            rows, compliance: [complianceRow(9, lastContact: iso(days: -1), managed: true)])
        let folder = dir.appendingPathComponent("device-compliance", isDirectory: true)
        let file = folder.appendingPathComponent(try XCTUnwrap(
            try FileManager.default.contentsOfDirectory(atPath: folder.path)
                .first { $0.hasSuffix(".json") }))
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
        defer { try? FileManager.default.setAttributes(
            [.posixPermissions: 0o644], ofItemAtPath: file.path) }
        let run = RunLog()
        let dash = CoreDashboard(
            config: try ConfigLoader.loadFromString(""), dataDir: dir, workbook: Workbook(),
            onLine: { run.add($0) }, now: Date())
        try dash.writeManagementHealth()
        XCTAssertEqual(run.all.map(\.text).filter { $0.contains("device-compliance") }, [
            "[warn] Management Health: the device-compliance snapshot could not be read; "
                + "the Macs are counted from the computers snapshot alone.",
        ])
    }

    /// A Mac whose `computers` row has no check-in is "Jamf binary missing" on the follow-up list
    /// until `device-compliance` dates it; once it does, the Mac is one the card counts as
    /// managed with the Jamf binary, so the list shows its expired profile instead and the
    /// binary-missing count drops it.
    func testAComplianceCheckInKeepsAMacOffJamfBinaryMissingAndListsItsFinding() throws {
        let rows = [mac(1, profile: 400, approved: true), neverInventoriedMac(9)]
        func reasons(_ pair: (HtmlReport, HtmlReport.Inputs)) -> [String] {
            pair.0.interventionMacs(
                pair.1.computers, now: Date(), interventions: pair.1.interventions).map(\.reason)
        }
        let alone = try inputs(try dataDir(rows, folder: "jamf-cli-data"))
        XCTAssertEqual(reasons(alone), ["Jamf binary missing"])
        XCTAssertEqual(alone.1.binaryMissingCount, 1)

        let dated = try inputs(try dataDir(
            rows, compliance: [complianceRow(9, lastContact: iso(days: -1), managed: true)],
            folder: "jamf-cli-data"))
        XCTAssertEqual(reasons(dated), ["MDM profile expired"])
        XCTAssertEqual(dated.1.binaryMissingCount, 0)
    }

    /// The label a snapshot is named by is the spelling it is saved under: a flat file or a
    /// folder, and the longest name where one is the start of another.
    func testASnapshotIsNamedByTheSpellingItIsSavedUnder() {
        let names = ["computers", "computers-list", "computers_list"]
        func spelling(_ path: String) -> String? {
            CoreDashboard.spelling(of: URL(fileURLWithPath: "/d/" + path), in: names)
        }
        XCTAssertEqual(spelling("computers_list_20261217T120000.json"), "computers_list")
        XCTAssertEqual(spelling("computers_20261217T120000.json"), "computers")
        XCTAssertEqual(spelling("computers-list/computers-list_20261217T120000.json"),
                       "computers-list")
        XCTAssertEqual(spelling("computers_list/20261217T120000.json"), "computers_list")
        XCTAssertNil(spelling("patch-status_20261217T120000.json"))
    }

    /// "Jamf binary missing" is judged on the merged Mac, as on the Devices list and Outreach
    /// (`BinaryMissingTests`): a row with no managed flag of its own that only `device-compliance`
    /// calls unmanaged, and that never checked in, is missing it, in the count and on the list.
    /// This replaces the check in 89561e2c that kept the row's own flag as a second condition.
    func testAFlagLessRowOnlyComplianceCallsUnmanagedIsJamfBinaryMissing() throws {
        var row = mac(9, profile: 400, approved: true)
        var general = row["general"] as? [String: Any] ?? [:]
        general["lastCheckIn"] = NSNull()
        general["managed"] = nil
        general["remoteManagement"] = nil
        row["general"] = general
        let pair = try inputs(try dataDir(
            [mac(1, profile: 400, approved: true), row],
            compliance: [complianceRow(9, managed: false)], folder: "jamf-cli-data"))
        XCTAssertEqual(pair.1.binaryMissingCount, 1)
        let macs = pair.0.interventionMacs(
            pair.1.computers, now: Date(), interventions: pair.1.interventions)
        XCTAssertEqual(macs.map(\.reason), ["Jamf binary missing"])
        XCTAssertEqual(macs.map(\.isStale), [false], "it is not also a stale Mac")
    }

    /// The row calls the Mac managed and `device-compliance` calls it unmanaged: unmanaged by
    /// either source counts, so the Mac that never checked in is missing the binary.
    func testSourcesThatDisagreeOnManagedStateMakeTheHtmlListCallTheMacUnmanaged() throws {
        var row = mac(9, profile: 400, approved: true)
        var general = row["general"] as? [String: Any] ?? [:]
        general["lastCheckIn"] = NSNull()
        general["managed"] = true
        row["general"] = general
        let pair = try inputs(try dataDir(
            [mac(1, profile: 400, approved: true), row],
            compliance: [complianceRow(9, managed: false)], folder: "jamf-cli-data"))
        XCTAssertEqual(pair.1.binaryMissingCount, 1)
        let macs = pair.0.interventionMacs(
            pair.1.computers, now: Date(), interventions: pair.1.interventions)
        XCTAssertEqual(macs.map(\.reason), ["Jamf binary missing"])
    }

    /// A Mac the scope leaves out is not on the follow-up list because the merge cleared its
    /// "Jamf binary missing": the list keeps a left-out row only while the merged Mac is still
    /// binary missing, so a check-in only `device-compliance` carries does not bring it back as
    /// a stale Mac the scope's own counts leave out.
    func testAScopedMacTheMergeClearedStaysOffTheFollowUpList() throws {
        var row = neverInventoriedMac(9)
        var general = row["general"] as? [String: Any] ?? [:]
        general["managed"] = false
        general["remoteManagement"] = ["managed": false]
        row["general"] = general
        let dir = try dataDir(
            [mac(1, profile: 400, approved: true), row],
            compliance: [complianceRow(9, lastContact: iso(days: -60), managed: false)],
            folder: "jamf-cli-data")
        // The scope counts the Macs from a security total and the overview (one Mac is left out).
        try GoldenFleetWorkspace.writeSnapshot(
            kind: "security", dataDir: dir, at: GoldenFleetClock.anchorNoon(),
            rows: [["section": "summary", "data": ["total_devices": 2]]])
        try GoldenFleetWorkspace.writeSnapshot(
            kind: "overview", dataDir: dir, at: GoldenFleetClock.anchorNoon(),
            rows: [["section": "Fleet", "resource": "Managed Computers", "value": "1"],
                   ["section": "Fleet", "resource": "Unmanaged Computers", "value": "1"]])
        func macs(_ yaml: String) throws -> [String] {
            let report = HtmlReport(config: try ConfigLoader.loadFromString(yaml), dataDir: dir)
            let loaded = report.loadInputs(for: Set(SectionID.allCases))
            return report.interventionMacs(
                loaded.interventionRows, now: Date(), interventions: loaded.interventions)
                .map(\.reason)
        }
        XCTAssertEqual(try macs("").count, 1, "set up: unscoped, the 60-day-old Mac is listed")
        XCTAssertEqual(try macs("devices:\n  exclude_unmanaged: true\n"), [])
    }

    /// A row that dates its own check-in is aged from that date, not from the day count a
    /// compliance row also carries: 3 days there would make a Mac last seen 40 days ago current.
    func testARowsOwnCheckInOutranksTheComplianceDayCount() throws {
        var row = mac(9, profile: 400, approved: true)
        var general = row["general"] as? [String: Any] ?? [:]
        general["lastCheckIn"] = iso(days: -40)
        general["reportDate"] = iso(days: -40)
        row["general"] = general
        var compliance = complianceRow(9, managed: true)
        compliance["days_since_contact"] = "3"
        let pair = try inputs(try dataDir(
            [mac(1, profile: 400, approved: true), row],
            compliance: [compliance], folder: "jamf-cli-data"))
        let macs = pair.0.interventionMacs(
            pair.1.computers, now: Date(), interventions: pair.1.interventions)
        XCTAssertEqual(macs.map(\.isStale), [true], "40 days, not 3")
    }

    /// A Mac `device-compliance` dates only by its own day count is checked in 3 days ago, not
    /// never: it is neither missing nor overdue, so only its management finding is listed.
    func testAComplianceDayCountIsTheMacsCheckInAgeInTheFollowUpList() throws {
        var compliance = complianceRow(9, managed: true)
        compliance["days_since_contact"] = "3"
        let pair = try inputs(try dataDir(
            [mac(1, profile: 400, approved: true), neverInventoriedMac(9)],
            compliance: [compliance], folder: "jamf-cli-data"))
        XCTAssertEqual(pair.1.binaryMissingCount, 0)
        XCTAssertEqual(pair.1.staleMacCount, 0, "3 days, not never")
        let macs = pair.0.interventionMacs(
            pair.1.computers, now: Date(), interventions: pair.1.interventions)
        XCTAssertEqual(macs.map(\.reason), ["MDM profile expired"])
        XCTAssertEqual(macs.map(\.isStale), [false])
    }

    /// The day's marker says whether the compliance snapshot completed the Macs: one that was
    /// read and lists rows, or none (missing, empty, past the cache limit or unreadable).
    func testTheSummaryBasisSaysWhetherTheComplianceSnapshotCompletedTheMacs() throws {
        let rows = [mac(1, profile: 400, approved: true), neverInventoriedMac(9)]
        let dating = [complianceRow(9, lastContact: iso(days: -1), managed: true)]
        func basis(_ dir: URL, limit: Int = 0, landed: Set<String> = ["computers"]) -> String? {
            ReportEngine.managementSummaryFigures(
                dataDir: dir, thresholds: ThresholdsConfig(), landed: landed,
                maxCacheAgeHours: limit, now: Date(), onLine: nil)?.management?.basis
        }
        let completed = ManagementSummary.basis(withCompliance: true)
        let alone = ManagementSummary.basis(withCompliance: false)
        XCTAssertEqual(basis(try dataDir(rows, compliance: dating)), completed)
        XCTAssertEqual(basis(try dataDir(rows)), alone, "none collected")
        XCTAssertEqual(basis(try dataDir(rows, compliance: [])), alone, "an empty list")
        XCTAssertNotEqual(completed, alone)

        let old = try dataDir(rows)
        try GoldenFleetWorkspace.writeSnapshot(
            kind: "device-compliance", dataDir: old,
            at: GoldenFleetClock.timestamp(
                dayOffset: -3, hour: 12, minute: 0, relativeTo: GoldenFleetClock.anchorNoon()),
            rows: dating)
        XCTAssertEqual(basis(old, limit: 0), completed)
        XCTAssertEqual(basis(old, limit: 24), alone, "past the cache limit")
    }

    // MARK: - Parity with the card

    /// The same rows read as the card reads them (`DeviceInventoryService.records`, one per Mac)
    /// give the three readers' health: one Mac on two rows with one Jamf ID counts once in both.
    func testTheReadersAndTheCardAgreeWhereOneMacHasTwoRows() throws {
        let rows = twiceWithEqualFacts + [mac(3, profile: 400, approved: true)]
        let now = Date()
        let card = ManagementHealth(
            records: DeviceInventoryService.records(
                computerRows: rows, complianceRows: [], snapshotDate: now).records,
            rule: StaleRule(days: 30), warningDays: 90, now: now, sections: .empty,
            diskLevels: .defaults)
        let reader = try XCTUnwrap(ManagementReport.health(
            computers: rows, compliance: [], complianceDate: nil, rule: StaleRule(days: 30),
            warningDays: 90, now: now, sections: .empty, diskLevels: .defaults, onLine: nil))
        XCTAssertEqual(ManagementSummary(health: reader), ManagementSummary(health: card))
        XCTAssertEqual(reader.managedCount, card.managedCount)
    }
}
