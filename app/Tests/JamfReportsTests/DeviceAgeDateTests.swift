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
}
