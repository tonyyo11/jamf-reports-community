import XCTest
@testable import JamfReports

/// Device ages are counted to the day their data was collected, not the day a screen or report
/// reads them. Every file is stamped three days ago; a date `days(n)` is n days before it.
@MainActor
final class DeviceAgeDateTests: XCTestCase {

    private let stamp = Date(
        timeIntervalSince1970: (Date().timeIntervalSince1970 - 3 * 86_400).rounded(.down))

    private func days(_ n: Double, before date: Date? = nil) -> Date {
        (date ?? stamp).addingTimeInterval(-(n * 86_400 + 6 * 3_600))
    }

    private func iso(_ date: Date) -> String { ISO8601DateFormatter().string(from: date) }

    private func mac(
        _ id: Int, checkIn: Date, inventory: Date? = nil, contact: Date? = nil,
        extra: [String: Any] = [:]
    ) -> [String: Any] {
        var general: [String: Any] = [
            "name": "Mac-\(id)", "lastCheckIn": iso(checkIn), "reportDate": iso(inventory ?? checkIn),
        ]
        if let contact { general["lastContact"] = iso(contact) }
        general.merge(extra) { _, new in new }
        return ["id": String(id), "general": general, "hardware": ["serialNumber": "SER\(id)"]]
    }

    private func row(_ id: Int, count: Int, extra: [String: Any] = [:]) -> [String: Any] {
        var row: [String: Any] = [
            "id": String(id), "name": "Mac-\(id)", "serial": "SER\(id)", "managed": true,
            "stale": false, "days_since_contact": String(count),
        ]
        row.merge(extra) { _, new in new }
        return row
    }

    // MARK: - Workspaces

    private var dataDir = URL(fileURLWithPath: "/")
    private var root = URL(fileURLWithPath: "/")

    private func workspace(_ profile: String, _ yaml: String = "") throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("JRC-AgeDate-\(UUID().uuidString)", isDirectory: true)
        let workspaces = base.appendingPathComponent("Jamf-Reports", isDirectory: true)
        root = workspaces.appendingPathComponent(profile, isDirectory: true)
        dataDir = root.appendingPathComponent("jamf-cli-data", isDirectory: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", workspaces.path, 1)
        addTeardownBlock {
            unsetenv("JRC_TEST_WORKSPACES_ROOT")
            try? FileManager.default.removeItem(at: base)
        }
        try FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true)
        try Data(yaml.utf8).write(to: root.appendingPathComponent("config.yaml"))
    }

    @discardableResult
    private func put(_ kind: String, _ object: Any, at date: Date? = nil) throws -> URL {
        let dir = dataDir.appendingPathComponent(kind, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(
            "\(kind)_\(GoldenFleetClock.stamp(date ?? stamp)).json")
        try JSONSerialization.data(withJSONObject: object).write(to: url)
        return url
    }

    private var security: [[String: Any]] {
        [["section": "summary", "data": ["total_devices": 2]]]
    }

    // MARK: - Readings

    private struct Screens {
        var devices: [String: StaleAge?]
        var devicesStale: Set<String>
        var outreachStale: Int
        var overview: [String: String]
        var overviewStale: Set<String>
    }

    private func screens(_ profile: String) async throws -> Screens {
        var products = EnvironmentProducts.demo
        products.products = [.jamfPro]
        let store = FleetDeviceStore()
        await store.load(
            workspace: profile,
            rules: DeviceRules(
                staleRule: StaleRule(days: 30), contactGapDays: 7, securityPolicy: .default,
                certWarningDays: 30, diskLevels: .defaults, securityAgent: nil),
            demoMode: false, products: products)
        let outreach = StaleDeviceService.snapshot(profile: profile, demoMode: false)
        let live = try await OverviewLiveDataLoader.load(
            profile: profile, sections: [.recentActivity])
        return Screens(
            devices: Dictionary(
                store.devices.map { ($0.name ?? "", $0.staleAge) }) { a, _ in a },
            devicesStale: Set(
                store.devices.filter { $0.reasons.contains(.stale) }.compactMap(\.name)),
            outreachStale: outreach.tierCounts.filter { $0.key != .recent }.values.reduce(0, +),
            overview: Dictionary(
                live.recentDevices.map { ($0.name, $0.lastSeen) }) { a, _ in a },
            overviewStale: Set(live.recentDevices.filter(\.isStale).map(\.name)))
    }

    private func html(_ yaml: String = "") throws -> HtmlReport {
        HtmlReport(config: try ConfigLoader.loadFromString(yaml), dataDir: dataDir)
    }

    private func sheet(
        _ name: String, _ yaml: String = "", now: Date = Date(),
        _ write: (CoreDashboard) throws -> Void
    ) throws -> [[String]] {
        let dashboard = CoreDashboard(
            config: try ConfigLoader.loadFromString(yaml), dataDir: dataDir,
            workbook: Workbook(), now: now)
        try write(dashboard)
        return Self.grid(try XCTUnwrap(dashboard.workbook.sheet(named: name)))
    }

    private static func grid(_ sheet: Worksheet) -> [[String]] {
        let cells = sheet.dedupedCells
        return Dictionary(grouping: cells, by: \.row).sorted { $0.key < $1.key }.map { _, row in
            row.sorted { $0.col < $1.col }.map { cell in
                switch cell.value {
                case .string(let s): s
                case .int(let i): String(i)
                case .double(let d): String(d)
                case .bool(let b): String(b)
                case .blank: ""
                }
            }
        }
    }

    private func value(_ grid: [[String]], _ label: String) -> String? {
        grid.first { $0.first == label && $0.count > 1 }?[1]
    }

    // MARK: - One day for the two Mac files

    func testTheNewerMacFileDatesEveryScreenAndReport() async throws {
        try workspace("agenewerfile")
        let seen = days(31)
        try put("computers", [mac(1, checkIn: seen)], at: stamp.addingTimeInterval(-6 * 86_400))
        try put("device-compliance", [row(1, count: 31, extra: ["last_contact": iso(seen)])])
        try put("security", security)

        let read = try await screens("agenewerfile")

        XCTAssertEqual(read.devices["Mac-1"] ?? nil, .days(31), "Devices")
        XCTAssertEqual(read.devicesStale, ["Mac-1"], "Devices stale")
        XCTAssertEqual(read.outreachStale, 1, "Outreach")
        XCTAssertEqual(read.overview["Mac-1"], "31 days", "Overview")
        XCTAssertEqual(read.overviewStale, ["Mac-1"], "Overview stale")
        XCTAssertEqual(try html().loadInputs(for: Set(SectionID.allCases)).staleMacCount, 1, "HTML")
        let health = try sheet("Check-in Health") { try $0.writeCheckinHealth() }
        XCTAssertNotNil(health.first { $0.first == "Mac-1" }, "no list row")
        XCTAssertTrue(
            subtitle(health, containing: "Ages counted to \(CoreDashboard.dayText(stamp))"),
            "the workbook counts to the newer file's day: \(health.prefix(3))")
    }

    func testAReportMadeLaterCountsToTheCollect() throws {
        try workspace("agelater")
        try put("computers", [mac(1, checkIn: days(29)), mac(2, checkIn: days(90))])
        try put("device-compliance", [row(1, count: 29), row(2, count: 90)])
        try put("security", security)

        let inputs = try html().loadInputs(for: Set(SectionID.allCases))

        XCTAssertEqual(inputs.staleMacCount, 1, "29 days at the collect, 32 today")
    }

    func testTheStaleFigureIsTheSameOnTheListTheSheetAndTheScreen() async throws {
        try workspace("agefigures")
        try put("computers", [mac(1, checkIn: days(29)), mac(2, checkIn: days(90))])
        try put("device-compliance", [row(1, count: 29), row(2, count: 90)])
        try put("security", security)

        let inputs = try html().loadInputs(for: Set(SectionID.allCases))
        let compliance = try sheet("Device Compliance") { try $0.writeDeviceCompliance() }
        let read = try await screens("agefigures")

        XCTAssertEqual(inputs.staleMacCount, 1, "HTML")
        XCTAssertEqual(compliance.filter { $0.count > 3 && $0[3] == "Yes" }.count, 1, "workbook")
        XCTAssertEqual(read.devicesStale, ["Mac-2"], "Devices")
    }

    /// The stale list of the rendered page, from its opening to the end of its table.
    private func staleList() async throws -> String {
        let out = root.appendingPathComponent("list.html")
        _ = try await html().generate(outputURL: out)
        let page = try String(contentsOf: out, encoding: .utf8)
        let start = try XCTUnwrap(page.range(of: "id=\"intervention-list\""), "no stale list")
        let end = try XCTUnwrap(page.range(of: "</table>", range: start.upperBound..<page.endIndex))
        return String(page[start.upperBound..<end.lowerBound])
    }

    func testTheRenderedStaleListShowsTheAgeAtTheCollectAndNamesTheDay() async throws {
        try workspace("agelist")
        try put("computers", [mac(1, checkIn: days(29)), mac(2, checkIn: days(90))])
        try put("device-compliance", [row(1, count: 29), row(2, count: 90)])
        try put("security", security)

        let list = try await staleList()

        XCTAssertTrue(list.contains("Mac-2"), list)
        XCTAssertFalse(list.contains("Mac-1"), "29 days at the collect")
        XCTAssertTrue(list.contains(">90</td>"), "age at the collect: \(list)")
        XCTAssertTrue(list.contains("as of \(CoreDashboard.dayText(stamp))"), "caption: \(list)")
    }

    private func subtitle(_ grid: [[String]], containing part: String) -> Bool {
        grid.contains { row in row.contains { $0.contains(part) } }
    }

    func testCheckInHealthSaysTheDayItsAgesAreCountedTo() throws {
        try workspace("agecaption")
        let older = stamp.addingTimeInterval(-6 * 86_400)
        try put("computers", [mac(1, checkIn: days(31))])
        try put("device-compliance", [row(1, count: 25)], at: older)

        let grid = try sheet("Check-in Health") { try $0.writeCheckinHealth() }

        let counted = "Ages counted to \(CoreDashboard.dayText(stamp))"
        XCTAssertTrue(subtitle(grid, containing: counted), "\(grid.prefix(3))")
        XCTAssertTrue(
            subtitle(grid, containing: "Check-in counts from \(CoreDashboard.dayText(older))"),
            "\(grid.prefix(3))")
    }

    /// The eight sheets that count ages to a day without listing a date of their own.
    private var daySheets: [(mobile: Bool, name: String, write: (CoreDashboard) throws -> Void)] {
        [
            (false, "Management Health", { try $0.writeManagementHealth() }),
            (false, "Active Devices", { try $0.writeActiveDevices() }),
            (false, "Compliance Posture", { try $0.writeCompliancePosture() }),
            (false, "Patch Summary Dashboard", { try $0.writePatchSummaryDashboard() }),
            (false, "Executive Summary", { try $0.writeExecutiveSummary() }),
            (false, "Device Compliance", { try $0.writeDeviceCompliance() }),
            (true, "Mobile Inventory", { try $0.writeMobileInventory() }),
            (true, "Mobile Fleet Summary", { try $0.writeMobileFleetSummary() }),
        ]
    }

    /// Mac files at `stamp`, the mobile file six days before it.
    private func daySheetWorkspace(_ profile: String, computers: Bool = true) throws -> Date {
        let mobileDay = stamp.addingTimeInterval(-6 * 86_400)
        try workspace(profile)
        // Management Health writes nothing until a Mac reports a management field.
        let managed = mac(1, checkIn: days(31), extra: [
            "mdmProfileExpiration": iso(Date().addingTimeInterval(10 * 86_400)),
        ])
        if computers { try put("computers", [managed]) }
        try put("device-compliance", [row(1, count: 31)])
        try put("security", security)
        try put("patch-status", [[
            "title": "T", "id": "1", "latest": "A", "on_latest": 1, "on_other": 0,
            "total": 1, "compliance_pct": "",
        ]])
        try put("mobile-device-inventory-details", [[
            "mobileDeviceId": "1", "deviceType": "iOS",
            "general": ["displayName": "Pad-1", "managed": true,
                        "lastInventoryUpdateDate": iso(days(2, before: mobileDay))],
        ]], at: mobileDay)
        return mobileDay
    }

    private func headerDays(_ grid: [[String]]) -> [String] {
        grid.prefix(3).joined().flatMap { $0.components(separatedBy: " | ") }
            .filter { $0.hasPrefix("Ages") }
    }

    func testEverySheetThatCountsToADayNamesIt() throws {
        let mobileDay = try daySheetWorkspace("agesheets")
        for (mobile, name, write) in daySheets {
            let grid = try sheet(name, bothBasis, write)
            let day = CoreDashboard.dayText(mobile ? mobileDay : stamp)
            XCTAssertEqual(headerDays(grid), ["Ages counted to \(day)"], name)
        }
    }

    /// On jamf-cli's own day counts no Mac age is counted to a day, so those sheets name none:
    /// the check-in basis, and a wider one with no `computers` file to read its dates from.
    func testASheetOnJamfCLIsOwnCountsNamesNoDay() throws {
        for (profile, yaml, computers) in [
            ("agesheetsdefault", "", true), ("agesheetsbare", bothBasis, false),
        ] {
            _ = try daySheetWorkspace(profile, computers: computers)
            for (mobile, name, write) in daySheets
            where !mobile && name != "Management Health" {
                XCTAssertEqual(headerDays(try sheet(name, yaml, write)), [], "\(profile) \(name)")
            }
        }
    }

    /// Management Health's expiry split is counted to the day whatever the basis; the mobile
    /// sheets name none when they hold only profiles and no device to age.
    func testADayIsNamedOnlyWhereAnAgeIsCounted() throws {
        _ = try daySheetWorkspace("agesheetsalways")
        let health = try sheet("Management Health") { try $0.writeManagementHealth() }
        XCTAssertEqual(headerDays(health), ["Ages counted to \(CoreDashboard.dayText(stamp))"])

        try workspace("agesheetsprofiles")
        try put("mobile-config-profiles", [["id": "1", "name": "Wi-Fi"]])
        let fleet = try sheet("Mobile Fleet Summary") { try $0.writeMobileFleetSummary() }
        XCTAssertEqual(headerDays(fleet), [])
    }

    func testCheckInHealthSaysWhenTheCollectDateIsUnknown() throws {
        try workspace("agecaptionunknown")
        try put("computers", [mac(1, checkIn: days(31))], at: Date().addingTimeInterval(3 * 86_400))
        try put("device-compliance", [row(1, count: 31)])

        let grid = try sheet("Check-in Health") { try $0.writeCheckinHealth() }

        XCTAssertTrue(
            subtitle(grid, containing: "collect date unknown, counted to the report's date"),
            "\(grid.prefix(3))")
    }

    func testActiveDevicesUnderAnInventoryBasisCountToTheCollect() throws {
        let basis = "thresholds:\n  stale_basis: [inventory]\n"
        try workspace("ageinventory", basis)
        try put("computers", [mac(1, checkIn: days(1), inventory: days(29))])
        try put("device-compliance", [row(1, count: 1)])

        let grid = try sheet("Active Devices", basis) { try $0.writeActiveDevices() }

        XCTAssertEqual(value(grid, "Active (in contact)"), "1")
        XCTAssertEqual(value(grid, "Stale Devices"), "0")
    }

    func testContactGapsAreCountedAtTheCollect() throws {
        try workspace("agegaps")
        // The report runs sixty days after the collect: stamped that far back.
        let collected = Date().addingTimeInterval(-60 * 86_400)
        let silent = mac(
            1, checkIn: days(25, before: collected), contact: days(1, before: collected))
        let fine = mac(2, checkIn: days(1, before: collected), contact: days(1, before: collected))
        try put("computers", [silent, fine], at: collected)
        try put("device-compliance", [row(1, count: 25), row(2, count: 1)], at: collected)

        let inputs = try html().loadInputs(for: Set(SectionID.allCases))
        let health = try sheet("Check-in Health") { try $0.writeCheckinHealth() }

        XCTAssertEqual(inputs.contactGapCounts, [.binarySilent: 1], "HTML")
        XCTAssertEqual(
            health.first { $0.first == "Mac-1" }?.last, "Jamf binary silent", "workbook reason")
    }

    func testTopNonCompliantDaysCountToTheCollect() async throws {
        try workspace("agenoncompliant")
        try put("computers", [mac(1, checkIn: days(10))])
        try put("device-compliance", [row(
            1, count: 10,
            extra: ["failures_count": 2, "last_contact": iso(days(10))])])
        try put("security", security)
        let out = root.appendingPathComponent("report.html")

        _ = try await html().generate(outputURL: out)

        let page = try String(contentsOf: out, encoding: .utf8)
        let cell = try XCTUnwrap(page.range(of: "SER1</td>"), "no non-compliant row")
        let after = page[cell.upperBound...].prefix(60)
        XCTAssertTrue(after.contains(">10</td>"), "days cell after the serial: \(after)")
    }

    func testCheckInHealthListsAsManyMacsAsItCounts() throws {
        try workspace("agehealthlist")
        try put("computers", [mac(1, checkIn: days(5)), mac(2, checkIn: days(20))])
        try put("device-compliance", [row(1, count: 5), row(2, count: 20)])

        let grid = try sheet("Check-in Health") { try $0.writeCheckinHealth() }

        let listed = grid.filter { ($0.first ?? "").hasPrefix("Mac-") }.compactMap(\.first)
        XCTAssertEqual(value(grid, "Overdue (>7 days)"), "1")
        XCTAssertEqual(listed, ["Mac-2"], "the list against the count")
    }

    func testAManagementReportJudgesCheckInsAtTheCollectAndExpiryToday() throws {
        try workspace("agemanagement")
        let soon = iso(Date().addingTimeInterval(10 * 86_400))
        // Expired since the collect: judged today, not at the collect.
        let past = iso(Date().addingTimeInterval(-86_400))
        try put("computers", [
            mac(1, checkIn: days(29), extra: ["mdmProfileExpiration": soon]),
            mac(2, checkIn: days(1), extra: ["mdmProfileExpiration": past]),
        ])

        let figures = try XCTUnwrap(
            html().loadInputs(for: Set(SectionID.allCases)).management).figures

        XCTAssertEqual(figures[.profileExpiringCheckingIn]?.count, 1)
        XCTAssertEqual(figures[.profileExpiringStale]?.count, 0)
        XCTAssertEqual(figures[.profileExpired]?.count, 1)
    }

    func testAMobileWorkbookAgeCountsToTheMobileFile() throws {
        try workspace("agemobile")
        try put("mobile-device-inventory-details", [[
            "mobileDeviceId": "1", "deviceType": "iOS",
            "general": ["displayName": "Pad-1", "managed": true,
                        "lastInventoryUpdateDate": iso(days(10))],
        ]])

        let grid = try sheet("Mobile Inventory") { try $0.writeMobileInventory() }

        let header = try XCTUnwrap(grid.first { $0.contains("Days Since Inventory") })
        let column = try XCTUnwrap(header.firstIndex(of: "Days Since Inventory"))
        let device = try XCTUnwrap(grid.first { $0.contains("Pad-1") }, "no device row: \(grid)")
        XCTAssertEqual(device[column], "10")
    }

    func testASchoolStaleSheetCountsToTheDeviceFile() throws {
        try workspace("ageschool")
        // 29 days at the file, 32 today.
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd HH:mm:ss"
        try put("school-devices", [
            SchoolRows.device(1, ["name": "Pad-1", "lastCheckin": format.string(from: days(29))]),
            SchoolRows.device(2, ["name": "Pad-2", "lastCheckin": format.string(from: days(40))]),
        ])
        let book = Workbook()
        let dashboard = SchoolDashboard(
            config: ReportConfig(), dataDir: dataDir, workbook: book, now: Date())

        try dashboard.writeSchoolStaleDevices()

        let grid = Self.grid(try XCTUnwrap(book.sheet(named: "Stale Devices")))
        XCTAssertFalse(grid.contains { $0.first == "Pad-1" }, "29 days at the file")
        let listed = try XCTUnwrap(grid.first { $0.first == "Pad-2" })
        XCTAssertEqual(listed.last, "40")
        XCTAssertTrue(
            subtitle(grid, containing: "Ages counted to \(CoreDashboard.dayText(stamp))"),
            "\(grid.prefix(3))")
    }

    /// A day is 24 hours, not a date on the calendar: 10-01 09:00 to 12-17 08:00 is an hour short
    /// of 77 days, and New York's clocks going back in between gives that hour.
    func testAnAgeIsWholeDaysOfElapsedTimeInAnyZone() throws {
        for (zone, expected) in [("UTC", 76), ("America/New_York", 77)] {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = try XCTUnwrap(TimeZone(identifier: zone))
            func at(_ month: Int, _ day: Int, _ hour: Int) throws -> Date {
                try XCTUnwrap(calendar.date(
                    from: DateComponents(year: 2026, month: month, day: day, hour: hour)))
            }
            let checkIn = try at(10, 1, 9), file = try at(12, 17, 8), run = try at(12, 17, 12)
            XCTAssertEqual(
                JudgingDate.file(file, run: run).wholeDays(since: checkIn), expected, zone)
        }
    }

    // MARK: - A date that cannot be used

    func testAnUndatedInventoryCountsToTheRunNotToTheOtherFile() async throws {
        try workspace("ageundatedinv")
        // Stamped over 26 hours ahead: that file has no usable date.
        try put("computers", [mac(1, checkIn: Date().addingTimeInterval(-31 * 86_400 - 3_600))],
                at: Date().addingTimeInterval(3 * 86_400))
        try put("device-compliance", [row(1, count: 31)],
                at: Date().addingTimeInterval(-6 * 86_400))
        try put("security", security)

        let read = try await screens("ageundatedinv")

        XCTAssertEqual(read.devices["Mac-1"] ?? nil, .days(31), "Devices")
        XCTAssertEqual(read.outreachStale, 1, "Outreach")
        XCTAssertEqual(read.overview["Mac-1"], "31 days", "Overview")
    }

    func testAnUndatedComplianceFileCountsToTheRunNotToTheInventory() async throws {
        try workspace("ageundatedcomp")
        try put("computers", [mac(1, checkIn: Date().addingTimeInterval(-31 * 86_400 - 3_600))],
                at: Date().addingTimeInterval(-6 * 86_400))
        try put("device-compliance", [row(1, count: 25)],
                at: Date().addingTimeInterval(3 * 86_400))
        try put("security", security)

        let read = try await screens("ageundatedcomp")

        XCTAssertEqual(read.devices["Mac-1"] ?? nil, .days(31), "Devices")
        XCTAssertEqual(read.outreachStale, 1, "Outreach")
        XCTAssertEqual(read.overview["Mac-1"], "31 days", "Overview")
    }

    /// A newer `computers` file that does not read supplies no Mac, so its date is not used.
    func testAnUnreadableNewerFileDoesNotDateTheCount() throws {
        try workspace("ageunreadable")
        let newer = try put("computers", [], at: stamp.addingTimeInterval(86_400))
        try Data("not json".utf8).write(to: newer)
        try put("device-compliance", [row(1, count: 31)])

        let loaded = DeviceInventoryService.load(profile: "ageunreadable", demoMode: false)
        let inputs = try html().loadInputs(for: Set(SectionID.allCases))

        XCTAssertEqual(loaded.judging?.day.timeIntervalSince1970, stamp.timeIntervalSince1970)
        XCTAssertEqual(inputs.judging.day.timeIntervalSince1970, stamp.timeIntervalSince1970)
    }

    /// Posture's "Checked in" under an inventory basis, and the Management card's "also stale".
    private func shareAndCard(_ profile: String) throws -> (passing: Int, evaluated: Int,
                                                            alsoStale: String) {
        let measure = try XCTUnwrap(SecurityPostureService.load(profile: profile)
            .scoreMeasures[SecurityScoreFactor.Kind.checkedIn.rawValue])
        let card = try XCTUnwrap(ManagementCard.load(
            profile: profile,
            inventory: DeviceInventoryService.load(profile: profile, demoMode: false),
            warningDays: 30, diskLevels: .defaults))
        let rows = card.gaps + card.warnings + card.counts
        let stale = try XCTUnwrap(rows.first {
            $0.id == "finding.\(ManagementHealth.Finding.profileExpiringStale.rawValue)"
        })
        return (measure.passing, measure.evaluated, stale.value)
    }

    private func expiringSoon(_ n: Double, checkIn: Date) -> [String: Any] {
        mac(1, checkIn: checkIn, extra: [
            "mdmProfileExpiration": iso(Date().addingTimeInterval(n * 86_400)),
        ])
    }

    private var inventoryBasis: String { "thresholds:\n  stale_basis: [inventory]\n" }

    func testAnUndatedInventoryAlsoDatesTheShareAndTheCardAtTheRun() throws {
        try workspace("ageshareundated", inventoryBasis)
        try put("computers", [expiringSoon(10, checkIn: Date().addingTimeInterval(
                    -31 * 86_400 - 3_600))],
                at: Date().addingTimeInterval(3 * 86_400))
        try put("device-compliance", [row(1, count: 31)],
                at: Date().addingTimeInterval(-6 * 86_400))
        try put("security", security)

        let shown = try shareAndCard("ageshareundated")

        XCTAssertEqual(shown.passing, 0, "Posture")
        XCTAssertEqual(shown.evaluated, 1)
        XCTAssertEqual(shown.alsoStale, L("\(1) of \(1) Macs"), "card")
    }

    func testAnUndatedComplianceFileAlsoDatesTheShareAndTheCardAtTheRun() throws {
        try workspace("ageshareundatedcomp", inventoryBasis)
        try put("computers", [expiringSoon(10, checkIn: Date().addingTimeInterval(
                    -31 * 86_400 - 3_600))],
                at: Date().addingTimeInterval(-6 * 86_400))
        try put("device-compliance", [row(1, count: 25)],
                at: Date().addingTimeInterval(3 * 86_400))
        try put("security", security)

        let shown = try shareAndCard("ageshareundatedcomp")

        XCTAssertEqual(shown.passing, 0, "Posture")
        XCTAssertEqual(shown.alsoStale, L("\(1) of \(1) Macs"), "card")
    }

    func testAStampHoursEarlyLeavesTheMacInTheShare() throws {
        try workspace("ageshareearly", inventoryBasis)
        let early = Date().addingTimeInterval(-3 * 3_600)
        try put("computers", [expiringSoon(10, checkIn: Date().addingTimeInterval(-3_600))],
                at: early)
        try put("device-compliance", [row(1, count: 0)], at: early)
        try put("security", security)

        let shown = try shareAndCard("ageshareearly")

        XCTAssertEqual(shown.passing, 1)
        XCTAssertEqual(shown.evaluated, 1)
    }

    /// A stamp has no zone and can read hours early: a date after it is today's, not the future.
    func testADateAfterTheStampButNotAfterTheRunIsZeroDays() async throws {
        try workspace("ageearlystamp")
        let early = Date().addingTimeInterval(-3 * 3_600)
        try put("computers", [mac(1, checkIn: Date().addingTimeInterval(-3_600))], at: early)
        try put("device-compliance", [row(1, count: 0)], at: early)
        try put("security", security)

        let read = try await screens("ageearlystamp")

        XCTAssertEqual(read.devices["Mac-1"] ?? nil, .days(0))
    }

    /// A scheduled run's `now` is its start, taken before the collect: the report still counts to
    /// the files the collect then saved.
    func testAReportCountsToFilesSavedAfterTheRunStarted() async throws {
        try workspace("agerunstart")
        let start = Date().addingTimeInterval(-2 * 86_400)
        let saved = Date().addingTimeInterval(-60)
        try put("computers", [mac(1, checkIn: saved.addingTimeInterval(-31 * 86_400 - 3_600))],
                at: saved)
        try put("device-compliance", [row(1, count: 31)], at: saved)
        try put("security", security)
        let out = root.appendingPathComponent("report.html")

        _ = try await ReportEngine.generateHTML(
            config: try ConfigLoader.loadFromString(""), dataDir: dataDir, outputURL: out,
            locateJamfCLI: { nil }, now: start)

        let page = try String(contentsOf: out, encoding: .utf8)
        XCTAssertTrue(
            page.contains("1 Mac has not checked in for more than 30 days."), "stale line missing")
    }

    /// The same for the workbook: a Mac inventoried between the run's start and the file's save
    /// is active, not dated in the future.
    func testAWorkbookKeepsAMacSeenDuringTheCollectActive() async throws {
        let basis = "thresholds:\n  stale_basis: [inventory]\n"
        try workspace("agerunstartbook", basis)
        let start = Date().addingTimeInterval(-3_600)
        let saved = Date().addingTimeInterval(-60)
        try put("computers", [mac(1, checkIn: saved, inventory: saved.addingTimeInterval(-600))],
                at: saved)
        try put("device-compliance", [row(1, count: 0)], at: saved)
        let out = root.appendingPathComponent("report.xlsx")

        _ = try await ReportEngine(config: try ConfigLoader.loadFromString(basis), dataDir: dataDir)
            .generateReport(outputURL: out, locateJamfCLI: { nil }, now: start)

        let tab = try XCTUnwrap(try XLSXReader.tabs(of: out).first { $0.name == "Active Devices" })
        let active = try XCTUnwrap(tab.rows.first { row in
            if case .text("Active (in contact)")? = row.first { return true }
            return false
        })
        XCTAssertTrue(XLSXReader.matches(active[1], csv: "1"), "active: \(active[1])")
    }

    // MARK: - A file stamped after the reading clock

    /// A file written by a clock that runs ahead, 20 hours after the reader's. A contact 30.5
    /// days before the reader's clock is 30 days old, not 31.
    private var clock: Date {
        Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down))
    }

    private func ahead(_ now: Date) -> Date { now.addingTimeInterval(20 * 3_600) }

    private func schoolSnapshot(devicesAt date: Date, seen: Date) throws
        -> SchoolFleetService.Snapshot {
        try workspace("ageschoolahead")
        try put("school-devices", [SchoolRows.device(1, ["lastCheckin": iso(seen)])], at: date)
        return SchoolFleetService.load(profile: "ageschoolahead")
    }

    func testAMobileFindingCountsNoLaterThanItsReader() throws {
        let now = clock
        try workspace("agemobileahead")
        try put("mobile-device-inventory-details", [[
            "mobileDeviceId": "1", "deviceType": "iOS",
            "general": ["displayName": "Pad-1", "managed": true,
                        "lastInventoryUpdateDate": iso(now.addingTimeInterval(-30.5 * 86_400))],
        ]], at: ahead(now))

        let card = mobileDevicesFindings(profile: "agemobileahead", staleDays: 30, now: now)

        let stale = card.findings.first { $0.mobileFilter == MobileFinding.stale.rawValue }
        XCTAssertEqual(stale?.affected, 0)
    }

    func testTheSchoolOverviewCountsNoLaterThanItsReader() throws {
        let now = clock
        let snapshot = try schoolSnapshot(
            devicesAt: ahead(now), seen: now.addingTimeInterval(-30.5 * 86_400))

        let values = try XCTUnwrap(schoolOverviewTileValues(
            snapshot, staleDays: 30, demoMode: false, scope: .whole, now: now))

        XCTAssertEqual(values.stale, 0)
    }

    func testPresentCountsSchoolNoLaterThanItsReader() throws {
        let now = clock
        let snapshot = try schoolSnapshot(
            devicesAt: ahead(now), seen: now.addingTimeInterval(-30.5 * 86_400))
        let load = PresentLoad(
            trendSnapshot: TrendStore.TrendSnapshot(
                summaries: [], latestSnapshotDate: nil, hasEverFetchedLive: true,
                bandSeries: [:], baselineNames: []),
            inventoryRows: nil, inventoryDate: nil, sofaRows: [], school: snapshot, scope: nil)
        let store = TrendStore()
        store.apply(
            load.trendSnapshot, profile: "any", range: .w4, generation: store.beginLoading())
        let settings = PresentSettings(
            layout: .standard,
            products: EnvironmentProducts(products: [.jamfSchool], composition: .macsOnly),
            selectedScoreCards: [], scoreCardOffered: { _, _ in false },
            labels: MetricLabelInputs(
                benchmarkLabel: nil, edrAgentName: nil, complianceIsProxy: false, staleDays: 30),
            story: .standard, staleRule: StaleRule(days: 30), percentFormat: .standard,
            aiSupported: true, alertLevels: [], openingRange: .w4, metricCandidates: [],
            demoProfile: nil, now: now)

        let present = PresentSnapshot.make(load: load, store: store, settings: settings)

        XCTAssertEqual(try XCTUnwrap(present.school).stale, 0)
    }

    func testProtectAlertAgesCountNoLaterThanTheirReader() throws {
        let now = clock
        let alert = try JSONDecoder().decode(
            ProtectAlertRow.self,
            from: JSONSerialization.data(withJSONObject: [
                "uuid": "a", "status": "New",
                "created": ISO8601Time.string(now.addingTimeInterval(-6.5 * 86_400)),
            ]))

        let ages = try XCTUnwrap(ProtectDashboardService.openAlertAges(
            [alert], asOf: ahead(now), now: now))

        XCTAssertEqual(ages.filter { $0.count > 0 }.map(\.band), [.oneToSevenDays])
    }

    /// The contact-gap findings, the Audit screen's and the report's, already count no later
    /// than their reader.
    func testAContactGapCountsNoLaterThanItsReader() throws {
        try workspace("agegapsahead")
        let now = clock
        let silent = mac(
            1, checkIn: now.addingTimeInterval(-60 * 86_400),
            contact: now.addingTimeInterval(-30.5 * 86_400))
        try put("computers", [silent], at: ahead(now))

        let inputs = try html().loadInputs(for: Set(SectionID.allCases))
        let audit = auditContactGapFindings(
            DeviceInventoryService.load(profile: "agegapsahead", demoMode: false))

        XCTAssertEqual(inputs.contactGapCounts, [.binarySilent: 1])
        XCTAssertEqual(audit.map(\.affected), [1, 0], "the Audit screen: binary, inventory")
    }

    // MARK: - Daily summary

    private let bothBasis = "thresholds:\n  stale_basis: [check_in, inventory]\n"

    private var summaries: URL {
        root.appendingPathComponent("snapshots/summaries", isDirectory: true)
    }

    /// The day's summary as a collect writes it: dated `day`, its start, and written at `run`.
    private func emit(
        _ yaml: String = "", day: Date = Date(), run: Date = Date()
    ) throws -> DailySummary {
        ReportEngine(config: try ConfigLoader.loadFromString(yaml), dataDir: dataDir)
            .emitSummaryJSON(summariesDir: summaries, day: day, run: run)
        return try XCTUnwrap(SummaryJSONParser.parseDirectory(summaries).first)
    }

    /// `day` with another saved `computers` name (nil: saved before the name was recorded).
    private func saved(
        _ day: DailySummary, computers: String?, dated date: String? = nil
    ) throws -> DailySummary {
        var object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(day)) as? [String: Any])
        var source = try XCTUnwrap(object["staleSource"] as? [String: Any])
        source["computers"] = computers
        object["staleSource"] = source
        if let date { object["date"] = date }
        return try JSONDecoder().decode(
            DailySummary.self, from: JSONSerialization.data(withJSONObject: object))
    }

    private func recount(
        _ days: [DailySummary], basis: [StaleBasis], maxAge: Int = 0
    ) -> [DailySummary] {
        TrendStore.resolvingStale(
            days, rule: StaleRule(days: 30, basis: basis), dataDir: dataDir,
            computersMaxAgeHours: maxAge, budget: 10)
    }

    /// Lab is 29 days from its files' date and 32 today; Desk is 90.
    private func putLabAndDesk() throws {
        try put("security", security)
        try put("computers", [mac(1, checkIn: days(29)), mac(2, checkIn: days(90))])
        try put("device-compliance", [row(1, count: 29), row(2, count: 90)])
    }

    func testTheSummaryAndTheListUnderItCountTheSameStaleMacs() throws {
        try workspace("sumlist")
        try putLabAndDesk()
        XCTAssertEqual(try emit(bothBasis).staleCount, 1, "summary")
        let inputs = try html(bothBasis).loadInputs(for: Set(SectionID.allCases))
        XCTAssertEqual(HtmlReport.staleFigure(inputs)?.count, 1, "headline")
        XCTAssertEqual(inputs.staleMacCount, 1, "list")
    }

    func testTheDayIsMeasuredAtItsFilesDateAndCountedThereAgain() throws {
        try workspace("sumrecount")
        try putLabAndDesk()
        let day = try emit(bothBasis)
        XCTAssertEqual(day.staleSource?.measuredAt, stamp)
        XCTAssertEqual(day.staleSource?.computers?.hasPrefix("computers_"), true)
        XCTAssertEqual(day.staleAges?.count(atDays: 31), 1, "a changed threshold")
        let again = try XCTUnwrap(recount([day], basis: [.inventory]).first)
        XCTAssertEqual(again.staleRule?.rule?.basis, [.inventory], "not counted again")
        XCTAssertEqual(again.staleCount, 1, "a changed basis")
    }

    /// A collect saves `device-compliance` before `computers`, both after it starts.
    func testTheDayIsNotMeasuredBeforeTheFilesItsCollectSaved() throws {
        try workspace("sumsplit")
        let before = stamp.addingTimeInterval(-7 * 86_400)
        try put("security", security)
        try put("computers", [mac(1, checkIn: days(60, before: before))], at: before)
        try put("device-compliance", [row(1, count: 29), row(2, count: 90)],
                at: stamp.addingTimeInterval(-300))
        try put("computers", [mac(1, checkIn: days(1)), mac(2, checkIn: days(90))])
        let day = try emit(bothBasis, day: stamp.addingTimeInterval(-600))
        XCTAssertGreaterThanOrEqual(day.staleSource?.measuredAt ?? .distantPast, stamp)
        let again = try XCTUnwrap(recount([day], basis: [.inventory]).first)
        XCTAssertEqual(again.staleRule?.rule?.basis, [.inventory], "not counted again")
        XCTAssertEqual(again.staleCount, 1)
    }

    /// One `computers` file stamped ahead of the write, as a Mac in another zone stamps it, and
    /// one past the cache limit at the day's date: the recount reads the file the day names.
    func testARecountReadsTheComputersFileTheDayNames() throws {
        let cases = [
            ("ahead", stamp.addingTimeInterval(7_200), stamp, 0),
            ("old", stamp.addingTimeInterval(-24.5 * 3_600), stamp.addingTimeInterval(-3_600), 24),
        ]
        for (label, stamped, start, maxAge) in cases {
            try workspace("sum\(label)")
            let before = stamp.addingTimeInterval(-7 * 86_400)
            try put("security", security)
            try put("computers", [mac(1, checkIn: days(60, before: before))], at: before)
            try put("computers", [mac(1, checkIn: days(1)), mac(2, checkIn: days(90))], at: stamped)
            try put("device-compliance", [row(1, count: 29), row(2, count: 90)])
            let day = try emit(bothBasis, day: start, run: stamp.addingTimeInterval(600))
            XCTAssertEqual(day.staleCount, 1, label)
            let again = try XCTUnwrap(
                recount([day], basis: [.inventory], maxAge: maxAge).first)
            XCTAssertEqual(again.staleRule?.rule?.basis, [.inventory], "\(label): not counted again")
            XCTAssertEqual(again.staleCount, 1, label)
        }
    }

    /// A Mac inventoried after its file's stamp and before the write is 0 days old on the day,
    /// and stays active when the day is counted again. A day saved without the `computers` name
    /// keeps the reading it was saved under.
    func testAMacSeenDuringTheWriteStaysActiveWhenTheDayIsCountedAgain() throws {
        try workspace("sumseen")
        try put("security", security)
        try put("computers", [mac(1, checkIn: stamp.addingTimeInterval(1_800))])
        try put("device-compliance", [row(1, count: 0)])
        let day = try emit(run: stamp.addingTimeInterval(3_600))
        XCTAssertEqual(day.activeDeviceCount, 1)
        XCTAssertEqual(recount([day], basis: [.inventory]).first?.activeDeviceCount, 1, "named")
        let older = try saved(day, computers: nil)
        XCTAssertEqual(recount([older], basis: [.inventory]).first?.activeDeviceCount, 0, "older")
    }

    func testDaysWithAndWithoutTheComputersNameAreMeasuredApart() throws {
        try workspace("sumapart")
        try put("security", security)
        try put("computers", [mac(1, checkIn: stamp.addingTimeInterval(1_800))])
        try put("device-compliance", [row(1, count: 0)])
        let day = try emit(run: stamp.addingTimeInterval(3_600))
        let yesterday = SummaryJSONParser.dateFormatter.string(
            from: Date().addingTimeInterval(-86_400))
        let older = try saved(day, computers: nil, dated: yesterday)
        let both = recount([older, day], basis: [.inventory]).sorted { $0.date < $1.date }
        XCTAssertEqual(both.map(\.activeDeviceCount), [0, 1])
    }

    func testABadOrGoneComputersNameFallsBackToThePickByDate() throws {
        for bad in ["5", "\"a/b.json\"", "\"\""] {
            let text = #"{"snapshot":"a.json","measuredAt":"2026-01-01T00:00:00Z","computers":"#
                + bad + "}"
            let source = try JSONDecoder().decode(StaleSource.self, from: Data(text.utf8))
            XCTAssertEqual(source.snapshot, "a.json", bad)
            XCTAssertNil(source.computers, bad)
        }
        try workspace("sumgone")
        try putLabAndDesk()
        let gone = try saved(
            try emit(bothBasis), computers: "computers_20000101T000000.json")
        let again = try XCTUnwrap(recount([gone], basis: [.inventory]).first)
        XCTAssertEqual(again.staleRule?.rule?.basis, [.inventory], "not counted again")
    }

    func testAnUnreadableComputersFileCostsNothingOnTheCheckInBasis() throws {
        try workspace("sumnull")
        try put("security", security)
        try put("device-compliance", [row(1, count: 29), row(2, count: 90)])
        try Data("null".utf8).write(to: try put("computers", [[String: Any]]()))
        let day = try emit()
        XCTAssertEqual(day.staleCount, 1)
        XCTAssertNotNil(day.staleSource)
        XCTAssertNil(day.staleSource?.computers)
    }

    func testEveryAgeInTheSummaryIsCountedToItsFilesDate() throws {
        try workspace("sumfigures")
        try put("security", security)
        try put("computers", [mac(1, checkIn: days(29)), mac(2, checkIn: days(4))])
        try put("device-compliance", [row(1, count: 29), row(2, count: 4)])
        let phone: [String: Any] = [
            "id": "1", "name": "Phone", "serialNumber": "MSER1", "deviceType": "iOS",
            "general": ["lastInventoryUpdateDate": iso(days(29))],
        ]
        try put("mobile-devices-list", [phone])
        let day = try emit(
            bothBasis + "security_policy:\n  score_factors:\n"
                + "    - factor: checked_in\n      weight: 1\n")
        XCTAssertEqual(day.securityScore, 100, "checked_in")
        XCTAssertEqual(day.lastSeenBuckets?.computers?.underSevenDays, 1, "4 days, not 7")
        XCTAssertEqual(day.lastSeenBuckets?.computers?.sevenDaysOrMore, 1)
        XCTAssertEqual(day.mobile?.stale, 0, "29 days, not 32")
    }

    /// A collect takes its start before it saves anything: its day is measured at the files.
    func testACollectMeasuresItsDayAfterTheFilesItSaves() async throws {
        try workspace("sumcollect", "jamf_cli:\n  profile: \"sumcollect\"\n")
        let started = Date()
        let seen = iso(started.addingTimeInterval(-86_400))
        let stub = root.appendingPathComponent("stub-cli")
        try """
        #!/bin/sh
        [ "$1 $2" = "config list" ] && { printf '%s' '[{"name":"sumcollect"}]'; exit 0; }
        case "$*" in
          *"report security"*) printf '%s' '[{"section":"summary","data":{"total_devices":1}}]' ;;
          *"report device-compliance"*)
            printf '%s' '[{"id":"1","serial":"SER1","days_since_contact":"1"}]' ;;
          *"computers list"*CERTIFICATES*) printf '[]' ;;
          *"computers list"*)
            printf '%s' '[{"id":"1","general":{"name":"Mac-1","lastCheckIn":"\(seen)"}}]' ;;
          *) printf '[]' ;;
        esac
        """.write(to: stub, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stub.path)
        _ = try await ReportEngine.collect(
            workspace: WorkspaceID(validating: "sumcollect"), profile: "sumcollect",
            workspacePaths: WorkspacePaths.self, force: true,
            authConfirmationProbe: { _, _ in true }, locateJamfCLI: { stub },
            refreshSOFA: { _ in (.empty, []) }, now: started.addingTimeInterval(-7_200),
            onLine: { _ in })
        let folder = try WorkspacePaths.summariesDir(for: "sumcollect")
        let day = try XCTUnwrap(SummaryJSONParser.parseDirectory(folder).first)
        XCTAssertGreaterThanOrEqual(
            day.staleSource?.measuredAt ?? .distantPast, started.addingTimeInterval(-2))
    }
}
