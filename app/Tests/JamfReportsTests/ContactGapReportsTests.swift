import XCTest
@testable import JamfReports

/// The contact gap in the workbook's Check-in Health sheet and the HTML report's Needs attention
/// list. Every Mac is invented; ages keep an hour clear of a day boundary.
final class ContactGapReportsTests: XCTestCase {

    private var roots: [URL] = []

    override func tearDown() {
        for root in roots { try? FileManager.default.removeItem(at: root) }
        roots.removeAll()
        super.tearDown()
    }

    // MARK: - Fixtures

    private func iso(daysAgo days: Double) -> String {
        ISO8601DateFormatter().string(from: Date().addingTimeInterval(-days * 86_400 - 3_600))
    }

    private func computer(
        _ id: Int, checkIn: Double?, inventory: Double?, contact: Double?
    ) -> [String: Any] {
        var general: [String: Any] = ["name": "Mac-\(id)"]
        if let checkIn { general["lastCheckIn"] = iso(daysAgo: checkIn) }
        if let inventory { general["reportDate"] = iso(daysAgo: inventory) }
        general["lastContact"] = contact.map { iso(daysAgo: $0) } ?? NSNull()
        return ["id": String(id), "general": general, "hardware": ["serialNumber": "SER\(id)"]]
    }

    private func complianceRow(_ id: Int, days: Int) -> [String: Any] {
        ["name": "Mac-\(id)", "serial": "SER\(id)", "managed": true, "stale": false,
         "days_since_contact": String(days)]
    }

    /// M1 is healthy. M2: the Jamf binary is silent (check-in 25 days old, contact yesterday).
    /// M3: checks in, inventory is 40 days old. M4: silent on every channel, no Last Contact.
    private var computers: [[String: Any]] {
        [
            computer(1, checkIn: 2, inventory: 2, contact: 1),
            computer(2, checkIn: 25, inventory: 25, contact: 1),
            computer(3, checkIn: 2, inventory: 40, contact: 1),
            computer(4, checkIn: 20, inventory: 20, contact: nil),
        ]
    }

    private var compliance: [[String: Any]] {
        [complianceRow(1, days: 2), complianceRow(2, days: 25), complianceRow(3, days: 2),
         complianceRow(4, days: 20)]
    }

    private let both = "thresholds:\n  stale_basis: [check_in, inventory]\n"

    /// Local noon `days` before the computers snapshot's day.
    private func noon(daysBefore days: Int) -> Date {
        GoldenFleetClock.timestamp(
            dayOffset: -days, hour: 12, minute: 0, relativeTo: GoldenFleetClock.anchorNoon())
    }

    private func dashboard(
        _ yaml: String, computers: [[String: Any]]?, moreCompliance: [[String: Any]] = [],
        complianceDaysOld: Int = 0
    ) throws -> CoreDashboard {
        let root = GoldenFleetWorkspace.freshRoot()
        roots.append(root)
        let dataDir = root.appendingPathComponent("data", isDirectory: true)
        let anchor = GoldenFleetClock.anchorNoon()
        try GoldenFleetWorkspace.writeSnapshot(
            kind: "device-compliance", dataDir: dataDir, at: noon(daysBefore: complianceDaysOld),
            rows: compliance + moreCompliance)
        if let computers {
            try GoldenFleetWorkspace.writeSnapshot(
                kind: "computers", dataDir: dataDir, at: anchor, rows: computers)
        }
        return CoreDashboard(
            config: try ConfigLoader.loadFromString(yaml), dataDir: dataDir, workbook: Workbook())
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

    private typealias SheetCell = (row: Int, col: Int, value: CellValue, format: CellFormat?)

    private func cells(_ dash: CoreDashboard, _ sheet: String) throws -> [SheetCell] {
        try XCTUnwrap(dash.workbook.sheet(named: sheet)?.dedupedCells, "no \(sheet)")
    }

    /// The cells of the first row whose first column reads `label`, by column.
    private func row(
        _ dash: CoreDashboard, _ sheet: String, _ label: String
    ) throws -> [Int: String] {
        let all = try cells(dash, sheet)
        let first = try XCTUnwrap(all.first { $0.col == 0 && text($0.value) == label },
                                  "\(sheet) has no \(label)")
        return Dictionary(uniqueKeysWithValues: all.filter { $0.row == first.row }
            .map { ($0.col, text($0.value)) })
    }

    private func subtitle(
        _ dash: CoreDashboard, _ sheet: String, prefix: String
    ) throws -> String? {
        try cells(dash, sheet).map { text($0.value) }.first { $0.hasPrefix(prefix) }
    }

    // MARK: - Check-in Health

    private static let detailTitles = ["Name", "Serial", "Last Contact", "Last Check-in",
                                       "Last Inventory", "Reason"]

    /// The detail table under the summary: one dictionary per Mac, keyed by column title.
    private func detail(_ dash: CoreDashboard) throws -> [[String: String]] {
        let all = try cells(dash, "Check-in Health")
        guard let header = all.first(where: { $0.col == 0 && text($0.value) == "Name" }) else {
            return []
        }
        var rows: [[String: String]] = []
        var next = header.row + 1
        while all.contains(where: { $0.row == next }) {
            var entry: [String: String] = [:]
            for (col, title) in Self.detailTitles.enumerated() {
                entry[title] = text(all.first { $0.row == next && $0.col == col }?.value ?? .blank)
            }
            rows.append(entry)
            next += 1
        }
        return rows
    }

    /// A Mac Jamf lists as unmanaged that never checked in is listed as missing its binary,
    /// never as "Jamf binary silent", even when MDM reaches it (#274).
    func testCheckInHealthNamesAMacWithoutTheJamfBinary() throws {
        var placeholder = computer(5, checkIn: nil, inventory: 3, contact: 1)
        var general = placeholder["general"] as? [String: Any] ?? [:]
        general["remoteManagement"] = ["managed": false]
        placeholder["general"] = general
        let dash = try dashboard("", computers: computers + [placeholder])
        try dash.writeCheckinHealth()

        let row = try XCTUnwrap(try detail(dash).first { $0["Name"] == "Mac-5" })
        XCTAssertEqual(row["Reason"], "Jamf binary missing")
    }

    /// The list reads each Mac as the Management Health card and the HTML report do: a Mac Jamf
    /// lists as unmanaged with no check-in of its own, whose check-in `device-compliance` carries,
    /// has the binary and is not listed.
    func testCheckInHealthKeepsAMacWhoseComplianceRowCarriesItsCheckInOffTheBinaryList() throws {
        var placeholder = computer(5, checkIn: nil, inventory: 3, contact: nil)
        var general = placeholder["general"] as? [String: Any] ?? [:]
        general["remoteManagement"] = ["managed": false]
        placeholder["general"] = general
        let alone = try dashboard("", computers: computers + [placeholder])
        try alone.writeCheckinHealth()
        XCTAssertEqual(try detail(alone).first { $0["Name"] == "Mac-5" }?["Reason"],
                       "Jamf binary missing", "set up: with no compliance row it is missing")

        let dated = try dashboard(
            "", computers: computers + [placeholder], moreCompliance: [complianceRow(5, days: 2)])
        try dated.writeCheckinHealth()
        XCTAssertFalse(try detail(dated).isEmpty, "set up: the list is written, with the others")
        XCTAssertNil(try detail(dated).first { $0["Name"] == "Mac-5" })
    }

    /// The workbook's list reads "Jamf binary missing" on the merged Mac, like the Devices list,
    /// Outreach and the HTML list: a row with no managed flag of its own that only
    /// `device-compliance` calls unmanaged, and one the row calls managed that compliance calls
    /// unmanaged, are both missing it when they never checked in.
    func testCheckInHealthCallsAMacMissingTheBinaryWhenEitherSourceSaysUnmanaged() throws {
        let bare = computer(5, checkIn: nil, inventory: nil, contact: nil)
        var managed = computer(6, checkIn: nil, inventory: 3, contact: nil)
        var general = managed["general"] as? [String: Any] ?? [:]
        general["remoteManagement"] = ["managed": true]
        managed["general"] = general
        func unmanaged(_ id: Int) -> [String: Any] {
            ["name": "Mac-\(id)", "serial": "SER\(id)", "managed": false]
        }
        let dash = try dashboard(
            "", computers: computers + [bare, managed],
            moreCompliance: [unmanaged(5), unmanaged(6)])
        try dash.writeCheckinHealth()
        let reasons = Dictionary(uniqueKeysWithValues: try detail(dash).compactMap { entry in
            entry["Name"].map { ($0, entry["Reason"] ?? "") }
        })
        XCTAssertEqual(reasons["Mac-5"], "Jamf binary missing")
        XCTAssertEqual(reasons["Mac-6"], "Jamf binary missing")
    }

    /// A Mac on two rows is listed once, as in the HTML report's list.
    func testCheckInHealthListsAMacOnTwoRowsOnce() throws {
        let twice = computer(2, checkIn: 25, inventory: 25, contact: 1)
        let dash = try dashboard("", computers: computers + [twice])
        try dash.writeCheckinHealth()
        XCTAssertEqual(try detail(dash).compactMap { $0["Name"] }, ["Mac-2", "Mac-3", "Mac-4"])
    }

    /// Of two rows of one Mac the list keeps the one that checked in last, as the HTML report's
    /// list does: the rows of a Mac share the merged dates, so the choice is made from each row's
    /// own, and two identical rows could not tell which was kept.
    func testCheckInHealthKeepsTheRowThatCheckedInLastOfAMacOnTwoRows() throws {
        func named(_ name: String, checkIn: Double) -> [String: Any] {
            var row = computer(2, checkIn: checkIn, inventory: checkIn, contact: 1)
            var general = row["general"] as? [String: Any] ?? [:]
            general["name"] = name
            row["general"] = general
            return row
        }
        for newerFirst in [false, true] {
            let pair = [named("Mac-2-older", checkIn: 40), named("Mac-2-newer", checkIn: 25)]
            let rows = [computers[0]] + (newerFirst ? pair.reversed() : pair)
                + [computers[2], computers[3]]
            let dash = try dashboard("", computers: rows)
            try dash.writeCheckinHealth()
            let names = try detail(dash).compactMap { $0["Name"] }
            XCTAssertTrue(names.contains("Mac-2-newer"), "newer first: \(newerFirst) \(names)")
            XCTAssertFalse(names.contains("Mac-2-older"), "newer first: \(newerFirst) \(names)")
        }
    }

    /// Of two rows of one Mac the one that dates its check-in beats one with no dates, whichever
    /// comes first and on either kind of basis: with the check-in and inventory dates the
    /// undated row ages as never, and on Last Contact alone it has no age and loses. The HTML
    /// report's list keeps the same row (`ManagementReadersMergedTests`).
    func testCheckInHealthKeepsTheDatedRowOverAnUndatedRowOfAMacOnTwoRows() throws {
        func named(_ name: String, dated: Bool) -> [String: Any] {
            var row = dated ? computer(2, checkIn: 25, inventory: 25, contact: 1)
                : computer(2, checkIn: nil, inventory: nil, contact: nil)
            var general = row["general"] as? [String: Any] ?? [:]
            general["name"] = name
            row["general"] = general
            return row
        }
        for yaml in [both, "thresholds:\n  stale_basis: [contact]\n"] {
            for datedFirst in [false, true] {
                let pair = [named("Mac-2-dated", dated: true), named("Mac-2-undated", dated: false)]
                let rows = [computers[0]] + (datedFirst ? pair : pair.reversed())
                    + [computers[2], computers[3]]
                let dash = try dashboard(yaml, computers: rows)
                try dash.writeCheckinHealth()
                let names = try detail(dash).compactMap { $0["Name"] }
                let context = "basis: \(yaml) dated first: \(datedFirst) \(names)"
                XCTAssertTrue(names.contains("Mac-2-dated"), context)
                XCTAssertFalse(names.contains("Mac-2-undated"), context)
            }
        }
    }

    func testCheckInHealthListsTheMacsWithTheirThreeDatesAndTheGap() throws {
        let dash = try dashboard("", computers: computers)
        try dash.writeCheckinHealth()
        let all = try cells(dash, "Check-in Health")
        let header = try XCTUnwrap(all.first { $0.col == 0 && text($0.value) == "Name" })
        let titles = (0..<6).map { col in
            text(all.first { $0.row == header.row && $0.col == col }?.value ?? .blank)
        }
        XCTAssertEqual(titles, Self.detailTitles)

        let rows = try detail(dash)
        XCTAssertEqual(rows.compactMap { $0["Name"] }, ["Mac-2", "Mac-3", "Mac-4"],
                       "the gaps first, then the Mac that is only overdue; M1 is left out")
        XCTAssertEqual(rows.compactMap { $0["Reason"] },
                       ["Jamf binary silent", "Inventory not updating", ""])
        let silent = try XCTUnwrap(rows.first { $0["Name"] == "Mac-2" })
        XCTAssertEqual(silent["Serial"], "SER2")
        for column in ["Last Contact", "Last Check-in", "Last Inventory"] {
            XCTAssertEqual(silent[column]?.count, 10, "\(column) is a yyyy-MM-dd date")
        }
        let none = try XCTUnwrap(rows.first { $0["Name"] == "Mac-4" })
        XCTAssertEqual(none["Last Contact"], "", "no Last Contact is left blank")
    }

    func testCheckInHealthIsUnchangedWithoutAComputersSnapshot() throws {
        let dash = try dashboard("", computers: nil)
        try dash.writeCheckinHealth()
        XCTAssertTrue(try detail(dash).isEmpty, "no snapshot, no dates, no table")
        XCTAssertEqual(try row(dash, "Check-in Health", "Overdue (>7 days)")[1], "2")
        XCTAssertEqual(try subtitle(dash, "Check-in Health", prefix: "Threshold")?
            .hasPrefix("Threshold: 7 days |"), true)
    }

    // MARK: - HTML report

    private func htmlReport(
        _ yaml: String, computers: [[String: Any]], compliance: [[String: Any]] = [],
        complianceDaysOld: Int = 0
    ) throws -> HtmlReport {
        let root = GoldenFleetWorkspace.freshRoot()
        roots.append(root)
        let dataDir = root.appendingPathComponent("jamf-cli-data", isDirectory: true)
        try GoldenFleetWorkspace.writeSnapshot(
            kind: "computers", dataDir: dataDir, at: GoldenFleetClock.anchorNoon(), rows: computers)
        if !compliance.isEmpty {
            try GoldenFleetWorkspace.writeSnapshot(
                kind: "device-compliance", dataDir: dataDir,
                at: noon(daysBefore: complianceDaysOld), rows: compliance)
        }
        return HtmlReport(config: try ConfigLoader.loadFromString(yaml), dataDir: dataDir)
    }

    func testTheNeedsAttentionListNamesBothGapKindsAndTheStaleCount() throws {
        let report = try htmlReport(both, computers: computers)
        let inputs = report.loadInputs(for: Set(SectionID.allCases))
        XCTAssertEqual(inputs.contactGapCounts[.binarySilent], 1)
        XCTAssertEqual(inputs.contactGapCounts[.inventoryStale], 1)
        let lines = report.attentionItems(inputs, shown: []).map(\.text)
        XCTAssertTrue(lines.contains("1 Mac has gone more than 30 days without a check-in or "
                                     + "inventory update."), "\(lines)")
        XCTAssertTrue(lines.contains("1 Mac is reached by MDM, but its Jamf binary has not "
                                     + "checked in for more than 14 days."), "\(lines)")
        XCTAssertTrue(lines.contains("1 Mac checks in, but its inventory has not updated for "
                                     + "more than 14 days."), "\(lines)")
    }

    func testTheGapSentencesAgreeInNumber() {
        XCTAssertEqual(HtmlReport.contactGapSentence(.binarySilent, count: 3, gapDays: 7),
                       "3 Macs are reached by MDM, but their Jamf binary has not checked in for "
                       + "more than 7 days.")
        XCTAssertEqual(HtmlReport.contactGapSentence(.inventoryStale, count: 3, gapDays: 7),
                       "3 Macs check in, but their inventory has not updated for more than 7 days.")
    }

    func testNoGapLineWhenNoMacShowsOne() throws {
        let macs = [computer(1, checkIn: 2, inventory: 2, contact: 1),
                    computer(4, checkIn: 20, inventory: 20, contact: nil)]
        let report = try htmlReport("", computers: macs)
        let inputs = report.loadInputs(for: Set(SectionID.allCases))
        XCTAssertTrue(inputs.contactGapCounts.isEmpty)
        XCTAssertFalse(report.attentionItems(inputs, shown: []).map(\.text)
            .contains { $0.contains("MDM") })
    }

    func testTheGapDaysSettingMovesTheCounts() throws {
        func counts(_ days: Int) throws -> [ContactGap: Int] {
            try htmlReport("thresholds:\n  contact_gap_days: \(days)\n", computers: computers)
                .contactGapCounts(computers, now: Date())
        }
        // M2's check-in lags its contact by 24 days, M3's inventory by 39.
        XCTAssertEqual(try counts(14), [.binarySilent: 1, .inventoryStale: 1])
        XCTAssertEqual(try counts(30), [.inventoryStale: 1])
        XCTAssertEqual(try counts(45), [:])
    }

    // MARK: - A check-in that is only a count

    /// Mac-6 and Mac-7 have no check-in date in `computers`; `device-compliance` says it was 2 and
    /// 30 days ago. Contact was yesterday, so the count puts Mac-6 a day behind it and Mac-7 29.
    private var countOnlyMacs: [[String: Any]] {
        [computer(6, checkIn: nil, inventory: 2, contact: 1),
         computer(7, checkIn: nil, inventory: 2, contact: 1)]
    }

    private var countOnlyCompliance: [[String: Any]] {
        [complianceRow(6, days: 2), complianceRow(7, days: 30)]
    }

    func testCheckInHealthDatesACheckInThatIsOnlyACount() throws {
        let dash = try dashboard(
            "", computers: computers + countOnlyMacs, moreCompliance: countOnlyCompliance)
        try dash.writeCheckinHealth()
        let rows = try detail(dash)
        XCTAssertNil(rows.first { $0["Name"] == "Mac-6" }, "a check-in 2 days ago is no gap")
        XCTAssertEqual(rows.first { $0["Name"] == "Mac-7" }?["Reason"], "Jamf binary silent")
    }

    func testTheNeedsAttentionGapDatesACheckInThatIsOnlyACount() throws {
        let macs = [computers[0]] + countOnlyMacs
        let report = try htmlReport(
            "", computers: macs, compliance: [complianceRow(1, days: 2)] + countOnlyCompliance)
        let inputs = report.loadInputs(for: Set(SectionID.allCases))
        XCTAssertEqual(inputs.contactGapCounts, [.binarySilent: 1])
        let listed = report.interventionMacs(
            macs, now: Date(), interventions: inputs.interventions)
        XCTAssertEqual(
            listed.compactMap { ($0.item["general"] as? [String: Any])?["name"] as? String },
            ["Mac-7"])
        XCTAssertEqual(listed.first?.gap, .binarySilent)
    }

    // MARK: - A count from an older snapshot

    /// Mac-8 has no check-in date. `device-compliance` was collected ten days before the
    /// computers list and said the check-in was 10 days old then: 20 days ago, 19 days behind
    /// yesterday's contact. Counted back from today the 10 reads 9 days behind, which is no gap.
    private var olderCountMacs: [[String: Any]] {
        [computer(8, checkIn: nil, inventory: 2, contact: 1)]
    }

    func testTheNeedsAttentionGapAgesACountFromItsOlderSnapshot() throws {
        let macs = olderCountMacs
        let report = try htmlReport(
            "", computers: macs, compliance: [complianceRow(8, days: 10)], complianceDaysOld: 10)
        let inputs = report.loadInputs(for: Set(SectionID.allCases))
        XCTAssertEqual(inputs.contactGapCounts, [.binarySilent: 1])
        XCTAssertEqual(
            report.contactGap(of: macs[0], now: Date(), interventions: inputs.interventions),
            .binarySilent)
        let listed = report.interventionMacs(
            macs, now: Date(), interventions: inputs.interventions)
        XCTAssertEqual(listed.first?.gap, .binarySilent)
    }

    /// The Check-in Health list names the Mac for its gap, not only as overdue (a count of 10 is
    /// more than its 7 days either way).
    func testCheckInHealthAgesACountFromItsOlderSnapshot() throws {
        let dash = try dashboard(
            "", computers: computers + olderCountMacs,
            moreCompliance: [complianceRow(8, days: 10)], complianceDaysOld: 10)
        try dash.writeCheckinHealth()
        XCTAssertEqual(try detail(dash).first { $0["Name"] == "Mac-8" }?["Reason"],
                       "Jamf binary silent")
    }

    // MARK: - A count whose snapshot has no readable date

    /// A snapshot file whose name is dated three days ahead has no readable day (`snapshotDate`),
    /// so its count has no time to be counted back from and rules nothing out. Mac-9's 2 would
    /// clear it from the day the count was taken, since yesterday's contact is 1 day ahead of it.
    private var undatedCountMacs: [[String: Any]] {
        [computer(9, checkIn: nil, inventory: 2, contact: 1)]
    }

    func testTheNeedsAttentionGapKeepsAMacWhoseCountHasNoDay() throws {
        let macs = undatedCountMacs
        let report = try htmlReport(
            "", computers: macs, compliance: [complianceRow(9, days: 2)], complianceDaysOld: -3)
        let inputs = report.loadInputs(for: Set(SectionID.allCases))
        XCTAssertEqual(inputs.contactGapCounts, [.binarySilent: 1])
        XCTAssertEqual(
            report.contactGap(of: macs[0], now: Date(), interventions: inputs.interventions),
            .binarySilent)
        let listed = report.interventionMacs(
            macs, now: Date(), interventions: inputs.interventions)
        XCTAssertEqual(listed.first?.gap, .binarySilent)
    }

    func testCheckInHealthKeepsAMacWhoseCountHasNoDay() throws {
        let dash = try dashboard(
            "", computers: computers + undatedCountMacs,
            moreCompliance: [complianceRow(9, days: 2)], complianceDaysOld: -3)
        try dash.writeCheckinHealth()
        XCTAssertEqual(try detail(dash).first { $0["Name"] == "Mac-9" }?["Reason"],
                       "Jamf binary silent")
    }

    /// The same Mac with a readable file of the same count is no gap: the fixture alone does not
    /// list it.
    func testTheSameCountWithAReadableDayIsNoGap() throws {
        let macs = undatedCountMacs
        let report = try htmlReport(
            "", computers: macs, compliance: [complianceRow(9, days: 2)], complianceDaysOld: 0)
        let inputs = report.loadInputs(for: Set(SectionID.allCases))
        XCTAssertTrue(inputs.contactGapCounts.isEmpty)
    }
}
