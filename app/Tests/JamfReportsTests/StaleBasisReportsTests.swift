import XCTest
@testable import JamfReports

/// The stale rule and the contact gap in the workbook, the CSV sheets and the HTML report.
/// Every Mac is invented; ages keep an hour clear of a day boundary.
final class StaleBasisReportsTests: XCTestCase {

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

    /// Device-compliance carries the check-in day count only.
    private var compliance: [[String: Any]] {
        [complianceRow(1, days: 2), complianceRow(2, days: 25), complianceRow(3, days: 2),
         complianceRow(4, days: 20)]
    }

    private let both = "thresholds:\n  stale_basis: [check_in, inventory]\n"

    private func dashboard(
        _ yaml: String, computers: [[String: Any]]? = nil, compliance: [[String: Any]]? = nil
    ) throws -> CoreDashboard {
        let root = GoldenFleetWorkspace.freshRoot()
        roots.append(root)
        let dataDir = root.appendingPathComponent("data", isDirectory: true)
        let anchor = GoldenFleetClock.anchorNoon()
        try GoldenFleetWorkspace.writeSnapshot(
            kind: "device-compliance", dataDir: dataDir, at: anchor,
            rows: compliance ?? self.compliance)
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

    // MARK: - Workbook sheets that count stale Macs

    func testActiveDevicesCountsTheCheckInAloneOnTheDefaultBasis() throws {
        let dash = try dashboard("", computers: computers)
        try dash.writeActiveDevices()
        XCTAssertEqual(try row(dash, "Active Devices", "Stale Devices")[1], "0",
                       "no check-in is more than 30 days old; M3's inventory is not counted")
        XCTAssertEqual(try subtitle(dash, "Active Devices", prefix: "Stale threshold")?
            .hasPrefix("Stale threshold: 30 days |"), true)
    }

    /// With no `computers` snapshot a contact basis counts the check-in alone, as the daily summary
    /// does (`StaleRule.applied`), so the three rows still add up to the fleet.
    func testActiveDevicesWithNoComputersSnapshotCountsTheCheckInAlone() throws {
        let dash = try dashboard(
            "thresholds:\n  stale_basis: [contact]\n  stale_device_days: 21\n")
        try dash.writeActiveDevices()
        XCTAssertEqual(try row(dash, "Active Devices", "Active (in contact)")[1], "3",
                       "2, 2 and 20 days; M2 is 25")
        XCTAssertEqual(try row(dash, "Active Devices", "Stale Devices")[1], "1")
        XCTAssertEqual(try row(dash, "Active Devices", CoreDashboard.notCountedLabel)[1], "0")
        XCTAssertEqual(try row(dash, "Active Devices", "Total Computers")[1], "4")
        XCTAssertEqual(try subtitle(dash, "Active Devices", prefix: "Stale threshold")?
            .hasPrefix("Stale threshold: 21 days |"), true,
                       "the subtitle names the rule that was applied, not the one configured")
    }

    /// A Mac `computers` calls unmanaged that never checked in has no Jamf binary, so its recent
    /// contact date does not make it active. The `computers` text wins over the compliance row's
    /// own flag, as it does on the Devices list.
    func testAMacWithNoJamfBinaryIsNotCountedActiveOrStale() throws {
        var noBinary = computer(5, checkIn: nil, inventory: nil, contact: 5)
        var general = try XCTUnwrap(noBinary["general"] as? [String: Any])
        general["remoteManagement"] = ["managed": false]
        noBinary["general"] = general
        let dash = try dashboard(
            "thresholds:\n  stale_basis: [contact]\n  stale_device_days: 30\n",
            computers: [computer(1, checkIn: 2, inventory: 2, contact: 1), noBinary],
            compliance: [
                complianceRow(1, days: 2),
                ["name": "Mac-5", "serial": "SER5", "managed": true, "stale": false,
                 "os_version": "26.0"],
            ])
        try dash.writeActiveDevices()
        XCTAssertEqual(try row(dash, "Active Devices", "Active (in contact)")[1], "1")
        XCTAssertEqual(try row(dash, "Active Devices", "Stale Devices")[1], "0")
        XCTAssertEqual(try row(dash, "Active Devices", CoreDashboard.notCountedLabel)[1], "1")
        XCTAssertEqual(try row(dash, "Active Devices", "Total Computers")[1], "2")
    }

    func testActiveDevicesCountsTheInventoryDateWhenTheBasisListsIt() throws {
        let dash = try dashboard(both, computers: computers)
        try dash.writeActiveDevices()
        XCTAssertEqual(try row(dash, "Active Devices", "Stale Devices")[1], "1",
                       "M3: checked in, but inventoried 40 days ago")
        XCTAssertEqual(try row(dash, "Active Devices", "Active (in contact)")[1], "3")
    }

    func testTheSubtitleNamesTheCountedDates() throws {
        let dash = try dashboard(
            "thresholds:\n  stale_basis: [check_in, inventory]\n  stale_device_days: 20\n",
            computers: computers)
        try dash.writeActiveDevices()
        // More than 20 days: M2 (check-in 25) and M3 (inventory 40); M4 at 20 is not.
        XCTAssertEqual(try row(dash, "Active Devices", "Stale Devices")[1], "2")
        let line = try subtitle(dash, "Active Devices", prefix: "Stale threshold")
        XCTAssertTrue(line?.contains("20 days since check-in or inventory update") == true,
                      line ?? "no subtitle")
    }

    func testThePatchSummaryActiveWindowFollowsTheBasis() throws {
        let dash = try dashboard(
            "thresholds:\n  stale_basis: [check_in, inventory]\n  stale_device_days: 20\n",
            computers: computers)
        try GoldenFleetWorkspace.writePatchStatus(
            dataDir: dash.dataDir, at: GoldenFleetClock.anchorNoon(), rows: [
                GoldenFleetWorkspace.patchRow(id: "1", title: "Chrome", onLatest: 8, total: 10),
            ])
        try dash.writePatchSummaryDashboard()
        XCTAssertEqual(try row(dash, "Patch Summary Dashboard", "Inactive Computers")[1], "2")
        XCTAssertEqual(try row(dash, "Patch Summary Dashboard", "Active Computers")[1], "2")
    }

    func testTheExecutiveSummaryTiersBucketByStaleAge() throws {
        let rows = [complianceRow(1, days: 2), complianceRow(2, days: 2), complianceRow(3, days: 2)]
        let macs = [
            computer(1, checkIn: 2, inventory: 2, contact: 1),
            computer(2, checkIn: 2, inventory: 50, contact: 1),
            computer(3, checkIn: 2, inventory: 200, contact: 1),
        ]
        let plain = try dashboard("", computers: macs, compliance: rows)
        let byDefault = CoreDashboard.executiveMetrics(config: plain.config, dataDir: plain.dataDir)
        XCTAssertEqual(byDefault.recentCount, 3, "every check-in is 2 days old")
        let widened = try dashboard(both, computers: macs, compliance: rows)
        let metrics = CoreDashboard.executiveMetrics(
            config: widened.config, dataDir: widened.dataDir)
        XCTAssertEqual(metrics.recentCount, 1)
        XCTAssertEqual(metrics.staleDays, widened.config.staleRule.days, "names the tiers' ranges")
        XCTAssertEqual(metrics.offlineCount, 1, "inventory 50 days old: 31 to 90")
        XCTAssertEqual(metrics.dormantCount, 1, "inventory 200 days old: past 180")
    }

    /// A threshold other than 30 reaches the tier counts and `staleDays` the tier labels are
    /// built from; the default-only test above passes with either left at 30.
    func testTheTiersFollowAConfiguredThresholdNotTheDefault() throws {
        let rows = [complianceRow(1, days: 2), complianceRow(2, days: 2), complianceRow(3, days: 2)]
        let macs = [
            computer(1, checkIn: 2, inventory: 2, contact: 1),
            computer(2, checkIn: 2, inventory: 50, contact: 1),
            computer(3, checkIn: 2, inventory: 200, contact: 1),
        ]
        let wide = try dashboard(
            "thresholds:\n  stale_basis: [check_in, inventory]\n  stale_device_days: 60\n",
            computers: macs, compliance: rows)
        let metrics = CoreDashboard.executiveMetrics(config: wide.config, dataDir: wide.dataDir)
        XCTAssertEqual(metrics.staleDays, 60, "the configured threshold, not the default 30")
        XCTAssertEqual(metrics.recentCount, 2, "inventory 50 days old is inside 60")
        XCTAssertEqual(metrics.offlineCount, 0)
        XCTAssertEqual(metrics.inactiveCount, 1, "inventory 200 days old: 181 to 360")
        XCTAssertEqual(metrics.dormantCount, 0)
    }

    // MARK: - Check-in Health

    func testCheckInHealthOverdueCountFollowsTheBasis() throws {
        let byDefault = try dashboard("", computers: computers)
        try byDefault.writeCheckinHealth()
        XCTAssertEqual(try row(byDefault, "Check-in Health", "Overdue (>7 days)")[1], "2",
                       "M2 and M4")
        let widened = try dashboard(both, computers: computers)
        try widened.writeCheckinHealth()
        XCTAssertEqual(try row(widened, "Check-in Health", "Overdue (>7 days)")[1], "3",
                       "M3's inventory is 40 days old")
        let line = try subtitle(widened, "Check-in Health", prefix: "Threshold")
        XCTAssertTrue(line?.contains("7 days since check-in or inventory update") == true,
                      line ?? "no subtitle")
    }

    func testCheckInHealthCountsTheCheckInAloneWithoutAComputersSnapshot() throws {
        let dash = try dashboard(both, computers: nil)
        try dash.writeCheckinHealth()
        XCTAssertEqual(try row(dash, "Check-in Health", "Overdue (>7 days)")[1], "2",
                       "no snapshot: the basis falls back to the check-in")
        XCTAssertEqual(try subtitle(dash, "Check-in Health", prefix: "Threshold")?
            .hasPrefix("Threshold: 7 days |"), true,
                       "the subtitle names the rule that was applied, not the one configured")
    }

    // MARK: - No computers snapshot: every site that ages a compliance row applies the rule

    /// A contact basis with no `computers` snapshot ages every Mac by its check-in alone, as the
    /// summary and the Active Devices tab do (`StaleRule.applied`). Under the configured rule no
    /// row has an age, and every Mac lands in Recent.
    func testTheExecutiveSummaryTiersWithNoComputersSnapshotUseTheCheckInAlone() throws {
        let rows = [complianceRow(1, days: 2), complianceRow(2, days: 2),
                    complianceRow(3, days: 100)]
        let dash = try dashboard("thresholds:\n  stale_basis: [contact]\n", compliance: rows)
        let metrics = CoreDashboard.executiveMetrics(config: dash.config, dataDir: dash.dataDir)
        XCTAssertEqual(metrics.recentCount, 2)
        XCTAssertEqual(metrics.inactiveCount, 1, "100 days: 91 to 180")
        XCTAssertEqual(metrics.offlineCount, 0)
    }

    // MARK: - A Mac with no usable date is not in contact

    /// Mac 2 has no date at all (and jamf-cli does not flag it); Mac 3's date is in the future.
    private var undated: [[String: Any]] {
        [complianceRow(1, days: 2), complianceRow(4, days: 10),
         ["name": "Mac-2", "serial": "SER2", "managed": true, "stale": false],
         complianceRow(3, days: -3)]
    }

    /// "Checked In" is the Macs in contact (`StaleRule.isActive`), not the total less the overdue:
    /// a Mac with no date or a date in the future is neither, and the sheet says how many.
    func testCheckInHealthDoesNotCountAMacWithNoUsableDateAsCheckedIn() throws {
        let dash = try dashboard("", compliance: undated)
        try dash.writeCheckinHealth()
        XCTAssertEqual(try row(dash, "Check-in Health", "Total Computers")[1], "4")
        XCTAssertEqual(try row(dash, "Check-in Health", "Checked In (within 7 days)")[1], "1")
        XCTAssertEqual(try row(dash, "Check-in Health", "Overdue (>7 days)")[1], "1")
        XCTAssertEqual(try row(dash, "Check-in Health", CoreDashboard.notCountedLabel)[1], "2")
    }

    func testCheckInHealthAddsNoRowWhenEveryMacHasADate() throws {
        let dash = try dashboard("")
        try dash.writeCheckinHealth()
        let labels = try cells(dash, "Check-in Health").map { text($0.value) }
        XCTAssertFalse(labels.contains(CoreDashboard.notCountedLabel))
        let total = try XCTUnwrap(Int(try row(dash, "Check-in Health", "Total Computers")[1] ?? ""))
        let overdue = try XCTUnwrap(
            Int(try row(dash, "Check-in Health", "Overdue (>7 days)")[1] ?? ""))
        XCTAssertEqual(
            try row(dash, "Check-in Health", "Checked In (within 7 days)")[1],
            String(total - overdue),
            "every Mac dated: in contact is the total less the overdue, as it was")
    }

    /// "Recent" is the Macs in contact: one with no date or a future date is in no tier, and the
    /// sheet says how many.
    func testTheExecutiveSummaryRecentTierCountsOnlyMacsInContact() throws {
        let dash = try dashboard("", compliance: undated)
        let metrics = CoreDashboard.executiveMetrics(config: dash.config, dataDir: dash.dataDir)
        XCTAssertEqual(metrics.recentCount, 2, "2 and 10 days")
        XCTAssertEqual(metrics.unagedCount, 2)
        let sheet = Workbook().addSheet("Executive Summary")
        dash.renderExecutiveSummaryRows(into: sheet, metrics: metrics)
        let labels = try XCTUnwrap(sheet.dedupedCells).map { text($0.value) }
        XCTAssertTrue(labels.contains(CoreDashboard.notCountedLabel))
    }

    /// The tiers hold the Macs in contact, as Active Devices counts them: a Mac `computers` calls
    /// unmanaged that never checked in has no Jamf binary, so its recent contact date is not
    /// Recent.
    func testTheExecutiveSummaryRecentTierLeavesOutAMacWithNoJamfBinary() throws {
        var noBinary = computer(5, checkIn: nil, inventory: nil, contact: 5)
        var general = try XCTUnwrap(noBinary["general"] as? [String: Any])
        general["remoteManagement"] = ["managed": false]
        noBinary["general"] = general
        let dash = try dashboard(
            "thresholds:\n  stale_basis: [contact]\n  stale_device_days: 30\n",
            computers: [computer(1, checkIn: 2, inventory: 2, contact: 1), noBinary],
            compliance: [
                complianceRow(1, days: 2),
                ["name": "Mac-5", "serial": "SER5", "managed": true, "stale": false,
                 "os_version": "26.0"],
            ])
        let metrics = CoreDashboard.executiveMetrics(config: dash.config, dataDir: dash.dataDir)
        XCTAssertEqual(metrics.recentCount, 1)
        XCTAssertEqual(metrics.unagedCount, 1)
        try dash.writeActiveDevices()
        XCTAssertEqual(try row(dash, "Active Devices", "Active (in contact)")[1], "1",
                       "the Active card and the tier hold the same Macs")
    }

    /// A Mac with no date that jamf-cli flags stale is stale on every count of stale Macs: the
    /// Executive Summary puts it in the first stale tier instead of leaving it out, as Check-in
    /// Health calls it overdue and Active Devices counts it stale.
    func testAFlaggedMacWithNoDateIsStaleOnEverySheetThatCountsStaleMacs() throws {
        let rows = [complianceRow(1, days: 2),
                    ["name": "Mac-2", "serial": "SER2", "managed": true, "stale": true]]
        let dash = try dashboard("", compliance: rows)
        let metrics = CoreDashboard.executiveMetrics(config: dash.config, dataDir: dash.dataDir)
        XCTAssertEqual(metrics.recentCount, 1)
        XCTAssertEqual(metrics.offlineCount, 1, "no age to place: the first stale tier")
        XCTAssertEqual(metrics.unagedCount, 0)
        try dash.writeActiveDevices()
        XCTAssertEqual(try row(dash, "Active Devices", "Stale Devices")[1], "1")
        try dash.writeCheckinHealth()
        XCTAssertEqual(try row(dash, "Check-in Health", "Overdue (>7 days)")[1], "1")
    }

    func testTheExecutiveSummaryHasNoNotCountedRowWhenEveryMacHasADate() throws {
        let dash = try dashboard("")
        let metrics = CoreDashboard.executiveMetrics(config: dash.config, dataDir: dash.dataDir)
        XCTAssertEqual(metrics.unagedCount, 0)
        let sheet = Workbook().addSheet("Executive Summary")
        dash.renderExecutiveSummaryRows(into: sheet, metrics: metrics)
        let labels = try XCTUnwrap(sheet.dedupedCells).map { text($0.value) }
        XCTAssertFalse(labels.contains(CoreDashboard.notCountedLabel))
    }

    // MARK: - Sheets that read the stale helpers with no computers snapshot

    private let contactRows: [[String: Any]] = [
        ["name": "Mac-1", "serial": "SER1", "managed": true, "stale": false,
         "days_since_contact": "2"],
        ["name": "Mac-2", "serial": "SER2", "managed": true, "stale": false,
         "days_since_contact": "2"],
        ["name": "Mac-3", "serial": "SER3", "managed": true, "stale": false,
         "days_since_contact": "100"],
    ]

    /// Compliance Posture counts and lists the stale Macs through the same helper as Active
    /// Devices: a contact basis with no `computers` snapshot reads the check-in alone, so the
    /// Mac at 100 days is stale, not "no date".
    func testCompliancePostureWithNoComputersSnapshotCountsTheCheckInAlone() throws {
        let dash = try dashboard(
            "thresholds:\n  stale_basis: [contact]\n", compliance: contactRows)
        try dash.writeCompliancePosture()
        XCTAssertEqual(try row(dash, "Compliance Posture", "Stale Devices (>30 days)")[1], "1")
        XCTAssertEqual(try row(dash, "Compliance Posture", "Mac-3")[3], "Yes")
    }

    /// A device-compliance snapshot that does not decode is not a fleet with no stale Macs: the
    /// stale row shows a dash beside the managed share's dash, never a measured 0.
    func testCompliancePostureShowsADashForStaleMacsWhenTheSnapshotDoesNotDecode() throws {
        let dash = try dashboard("", compliance: contactRows)
        let folder = dash.dataDir.appendingPathComponent("device-compliance")
        for file in try FileManager.default.contentsOfDirectory(atPath: folder.path) {
            try Data("{ not valid json".utf8).write(to: folder.appendingPathComponent(file))
        }
        try dash.writeCompliancePosture()
        XCTAssertEqual(try row(dash, "Compliance Posture", "Stale Devices (>30 days)")[1],
                       "\u{2014}")
        XCTAssertEqual(try row(dash, "Compliance Posture", "Device Compliance (managed %)")[1],
                       "\u{2014}")
    }

    /// No device-compliance snapshot, or an empty one, is no measure of stale Macs: the same
    /// dash, where the sibling sheets count an empty list as no data too.
    func testCompliancePostureShowsADashForStaleMacsWhenTheSnapshotIsMissingOrEmpty() throws {
        let dash = try dashboard("", compliance: contactRows)
        let folder = dash.dataDir.appendingPathComponent("device-compliance")
        for file in try FileManager.default.contentsOfDirectory(atPath: folder.path) {
            try Data("[]".utf8).write(to: folder.appendingPathComponent(file))
        }
        try dash.writeCompliancePosture()
        XCTAssertEqual(try row(dash, "Compliance Posture", "Stale Devices (>30 days)")[1],
                       "\u{2014}", "an empty list")
        // A new dashboard: the first one cached the list it read.
        let missing = try dashboard("", compliance: contactRows)
        try FileManager.default.removeItem(
            at: missing.dataDir.appendingPathComponent("device-compliance"))
        try missing.writeCompliancePosture()
        XCTAssertEqual(try row(missing, "Compliance Posture", "Stale Devices (>30 days)")[1],
                       "\u{2014}", "a missing folder")
    }

    /// The Patch Summary Dashboard's window names the rule it counted: with no `computers`
    /// snapshot, the check-in alone.
    func testThePatchSummaryWindowNamesTheAppliedRuleWithNoComputersSnapshot() throws {
        let dash = try dashboard(both, compliance: contactRows)
        try GoldenFleetWorkspace.writePatchStatus(
            dataDir: dash.dataDir, at: GoldenFleetClock.anchorNoon(), rows: [
                GoldenFleetWorkspace.patchRow(id: "1", title: "Chrome", onLatest: 8, total: 10),
            ])
        try dash.writePatchSummaryDashboard()
        let line = try subtitle(dash, "Patch Summary Dashboard", prefix: "Source")
        XCTAssertTrue(line?.contains("Active window: 30 days |") == true, line ?? "no subtitle")
        XCTAssertEqual(try row(dash, "Patch Summary Dashboard", "Active Computers")[1], "2",
                       "2 and 2 days; the Mac at 100 is stale")
    }

    /// With no Mac in contact the rescale ratio is 0 and every title's adjusted total is 0; the
    /// sheet says why instead of printing zeros under a title that has devices.
    func testThePatchSummarySaysWhenNoMacHasAUsableDate() throws {
        let undatedRows: [[String: Any]] = [
            ["name": "Mac-1", "serial": "SER1", "managed": true, "stale": false],
            ["name": "Mac-2", "serial": "SER2", "managed": true, "stale": false],
        ]
        let dash = try dashboard("", compliance: undatedRows)
        try GoldenFleetWorkspace.writePatchStatus(
            dataDir: dash.dataDir, at: GoldenFleetClock.anchorNoon(), rows: [
                GoldenFleetWorkspace.patchRow(id: "1", title: "Chrome", onLatest: 8, total: 10),
            ])
        try dash.writePatchSummaryDashboard()
        XCTAssertEqual(try row(dash, "Patch Summary Dashboard", "Active Computers")[1], "0")
        XCTAssertEqual(try patchSummaryNotes(dash).count, 1)
    }

    /// The note says what is true of both fleets that read 0: every Mac dated and stale, or none
    /// dated. It names the window, not a cause only one of them has.
    func testThePatchSummaryNoteDoesNotBlameMissingDatesOnAFleetThatIsAllStale() throws {
        let allStale: [[String: Any]] = [complianceRow(1, days: 100), complianceRow(2, days: 200)]
        let dash = try dashboard("", compliance: allStale)
        try GoldenFleetWorkspace.writePatchStatus(
            dataDir: dash.dataDir, at: GoldenFleetClock.anchorNoon(), rows: [
                GoldenFleetWorkspace.patchRow(id: "1", title: "Chrome", onLatest: 8, total: 10),
            ])
        try dash.writePatchSummaryDashboard()
        XCTAssertEqual(try row(dash, "Patch Summary Dashboard", "Active Computers")[1], "0")
        let notes = try patchSummaryNotes(dash)
        XCTAssertEqual(notes.count, 1)
        XCTAssertFalse(notes.contains { $0.contains("usable date") }, "every Mac has a date")
    }

    private func patchSummaryNotes(_ dash: CoreDashboard) throws -> [String] {
        try cells(dash, "Patch Summary Dashboard").map { text($0.value) }
            .filter { $0.hasPrefix("No Mac is in contact within") }
    }

    func testThePatchSummaryAddsNoNoteWhenAMacHasADate() throws {
        let dash = try dashboard("", compliance: contactRows)
        try GoldenFleetWorkspace.writePatchStatus(
            dataDir: dash.dataDir, at: GoldenFleetClock.anchorNoon(), rows: [
                GoldenFleetWorkspace.patchRow(id: "1", title: "Chrome", onLatest: 8, total: 10),
            ])
        try dash.writePatchSummaryDashboard()
        XCTAssertTrue(try patchSummaryNotes(dash).isEmpty)
    }

    /// The score's rows name the dates the score counted: with no `computers` snapshot the
    /// `checked_in` factor counts the check-in alone, so its row does not say "inventoried".
    func testTheScoreRowNamesTheCheckInAloneWithNoComputersSnapshot() throws {
        let yaml = """
            thresholds:
              stale_basis: [check_in, inventory]
            security_policy:
              score_factors:
                - {factor: checked_in, weight: 10}
            """
        let dash = try dashboard(yaml, compliance: [complianceRow(1, days: 2)])
        try GoldenFleetWorkspace.writeJSON(
            GoldenFleetWorkspace.securitySummaryPayload(
                total: 4, filevault: 4, sip: 4, firewall: 4, gatekeeper: 4),
            to: dash.dataDir.appendingPathComponent(
                "security/security_\(GoldenFleetClock.stamp(GoldenFleetClock.anchorNoon())).json"))
        let metrics = CoreDashboard.executiveMetrics(config: dash.config, dataDir: dash.dataDir)
        XCTAssertEqual(
            dash.scoreFactorRows(metrics).map(\.0), ["Score — Checked in within 30 days"])
    }

    // MARK: - HTML report

    private func htmlReport(_ yaml: String, computers: [[String: Any]]) throws -> HtmlReport {
        let root = GoldenFleetWorkspace.freshRoot()
        roots.append(root)
        let dataDir = root.appendingPathComponent("jamf-cli-data", isDirectory: true)
        try GoldenFleetWorkspace.writeSnapshot(
            kind: "computers", dataDir: dataDir, at: GoldenFleetClock.anchorNoon(), rows: computers)
        return HtmlReport(config: try ConfigLoader.loadFromString(yaml), dataDir: dataDir)
    }

    private func name(_ item: [String: Any]) -> String? {
        (item["general"] as? [String: Any])?["name"] as? String
    }

    func testTheInterventionListFollowsTheBasisAndNamesIt() throws {
        let widened = try htmlReport(both, computers: computers)
        let stale = widened.staleComputers(computers, now: Date())
        XCTAssertEqual(stale.map { name($0.item) }, ["Mac-3"], "M3: inventory 40 days old")
        XCTAssertEqual(stale.map(\.age), [.days(40)])
        let block = widened.buildInterventionList(computersInventory: computers, now: Date())
        // Mac-3 is stale on the inventory date and shows a gap; Mac-2 only shows a gap.
        XCTAssertTrue(block.html.contains("Macs to follow up (2)"), block.html)
        XCTAssertTrue(block.html.contains(
            "1 with no check-in or inventory update for more than 30 days, 2 with a contact gap"),
            block.html)
        XCTAssertTrue(block.html.contains("Days Since Check-in or Inventory Update"))

        let plain = try htmlReport("", computers: computers)
        XCTAssertTrue(plain.staleComputers(computers, now: Date()).isEmpty)
        let quiet = [computer(4, checkIn: 20, inventory: 20, contact: nil)]
        XCTAssertEqual(plain.buildInterventionList(computersInventory: quiet, now: Date()).omission,
                       "no Mac has gone more than 30 days without a check-in")
        let idle = [computer(5, checkIn: 40, inventory: 40, contact: nil)]
        XCTAssertTrue(plain.buildInterventionList(computersInventory: idle, now: Date()).html.contains(
            "Macs with no check-in for more than 30 days (1)"))
    }

    func testAMacWithNoInventoryDateIsOldestInTheList() throws {
        let macs = [computer(1, checkIn: 2, inventory: nil, contact: 1),
                    computer(2, checkIn: 2, inventory: 200, contact: 1)]
        let report = try htmlReport(both, computers: macs)
        let stale = report.staleComputers(macs, now: Date())
        XCTAssertEqual(stale.map { name($0.item) }, ["Mac-1", "Mac-2"])
        XCTAssertEqual(stale.map(\.age), [.never, .days(200)])
        let html = report.buildInterventionList(computersInventory: macs, now: Date()).html
        XCTAssertTrue(html.contains("never"))
    }

    func testTheDefaultHTMLWordingIsUnchanged() {
        XCTAssertEqual(HtmlReport.staleSentence(1, rule: StaleRule(days: 30)),
                       "1 Mac has not checked in for more than 30 days.")
        XCTAssertEqual(HtmlReport.staleSentence(4, rule: StaleRule(days: 21)),
                       "4 Macs have not checked in for more than 21 days.")
        XCTAssertEqual(HtmlReport.staleSentence(
            2, rule: StaleRule(days: 30, basis: [.checkIn, .inventory])),
            "2 Macs have gone more than 30 days without a check-in or inventory update.")
    }
}
