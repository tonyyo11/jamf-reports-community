import Foundation
import XCTest
@testable import JamfReports

/// The workbook tabs over the fleet-scope fixture (30 Macs: 4 unmanaged, 2 with no managed
/// state, one pair sharing a serial, a security row with no serial; 10 mobile devices, 2
/// unmanaged) with `devices.exclude_unmanaged` on, compared to the daily summary over the same
/// files. The default-off twin is `FleetScopeDefaultOffTests`.
final class FleetScopeWorkbookTests: XCTestCase {

    private var root: URL!
    private var dataDir: URL!

    private static let day: Date = {
        var parts = DateComponents()
        parts.year = 2026; parts.month = 12; parts.day = 17; parts.hour = 12
        return Calendar.current.date(from: parts) ?? Date()
    }()

    override func setUpWithError() throws {
        try super.setUpWithError()
        root = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("JRC-ScopeBook-\(UUID().uuidString)", isDirectory: true)
        dataDir = root.appendingPathComponent("jamf-cli-data", isDirectory: true)
        for kind in ["computers", "device-compliance", "security", "ea-results", "overview",
                     "mobile-devices-list"] {
            try install(kind, object: try fixture(kind))
        }
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
        try super.tearDownWithError()
    }

    private func fixture(_ kind: String) throws -> Any {
        try JSONSerialization.jsonObject(
            with: Data(contentsOf: TestFixtures.dir("fleet-scope/\(kind)/\(kind).json")))
    }

    private func install(_ kind: String, object: Any, hoursAgo: Double = 1) throws {
        let target = dataDir.appendingPathComponent(kind, isDirectory: true)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        let stamp = GoldenFleetClock.stamp(Self.day.addingTimeInterval(-3600 * hoursAgo))
        try JSONSerialization.data(withJSONObject: object)
            .write(to: target.appendingPathComponent("\(kind)_\(stamp).json"))
    }

    private let on = "devices:\n  exclude_unmanaged: true\n"

    private func dashboard(_ yaml: String? = nil) throws -> (CoreDashboard, Workbook) {
        let workbook = Workbook()
        let config = try yaml.map { try ConfigLoader.loadFromString($0) } ?? ReportConfig()
        return (CoreDashboard(config: config, dataDir: dataDir, workbook: workbook, now: Self.day),
                workbook)
    }

    /// One tab as rows of cell text; nil when the tab was not written.
    private func tab(_ name: String, config yaml: String? = nil) throws -> [[String]]? {
        let (dash, workbook) = try dashboard(yaml)
        guard let write = dash.sheetPlan.first(where: { $0.name == name })?.write else { return nil }
        try? write()
        return workbook.worksheets.first { $0.name == name }?.csvText()?
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.split(separator: ",", omittingEmptySubsequences: false).map(String.init) }
    }

    /// The value beside `label` in column A.
    private func value(_ label: String, in rows: [[String]]?) -> String? {
        rows?.first { $0.first == label }.flatMap { $0.count > 1 ? $0[1] : nil }
    }

    private func summary(config yaml: String) throws -> DailySummary {
        let summariesDir = root.appendingPathComponent("summaries", isDirectory: true)
        try? FileManager.default.removeItem(at: summariesDir)
        let engine = ReportEngine(config: try ConfigLoader.loadFromString(yaml), dataDir: dataDir)
        XCTAssertEqual(
            engine.emitSummaryJSON(
                summariesDir: summariesDir,
                liveKinds: ["computers", "security", "mobile-devices-list"], day: Self.day),
            .wrote)
        let file = summariesDir.appendingPathComponent(
            "summary_\(SummaryJSONParser.dateFormatter.string(from: Self.day)).json")
        return try SummaryJSONParser.decode(Data(contentsOf: file))
    }

    /// The rows of a tab under the data lines (those after the header row named `header`).
    private func dataRows(_ rows: [[String]]?, after header: String) -> [[String]] {
        guard let at = rows?.firstIndex(where: { $0.first == header }) else { return [] }
        return (rows ?? [])[(at + 1)...].prefix { $0.first?.isEmpty == false }.map { $0 }
    }

    // MARK: Agreement with the summary

    func testTheExecutiveSummaryReadsTheFiguresTheSummaryRecords() throws {
        let kept = try summary(config: on)
        let rows = try tab("Executive Summary", config: on)
        XCTAssertEqual(value("Total Computers", in: rows), "\(try XCTUnwrap(kept.totalDevices))")
        XCTAssertEqual(kept.totalDevices, 26)
        XCTAssertEqual(value("Unmanaged Left Out", in: rows), "\(try XCTUnwrap(kept.fleetScope?.macsLeftOut))")
        XCTAssertNil(value("Managed Devices", in: rows), "the managed count is not printed")
        XCTAssertEqual(value("FileVault Coverage", in: rows), "92.3%")
        XCTAssertEqual(value("SIP Coverage", in: rows), "96.2%")
        XCTAssertEqual(value("Firewall Coverage", in: rows), "46.2%")
        XCTAssertEqual(kept.fileVaultPct, 92.3)
        XCTAssertEqual(kept.sipPct, 96.2)
        XCTAssertEqual(kept.firewallPct, 46.2)
        let score = try XCTUnwrap(kept.securityScore)
        XCTAssertEqual(value("Security Score", in: rows), "\(score) / 100 (B)",
                       "one fleet, one score on every surface")
    }

    func testActionItemsStayWholeFleetOnTheSheetAsInTheSummary() throws {
        let off = try tab("Executive Summary")
        let on = try tab("Executive Summary", config: on)
        for label in ["P0 Action Items (FV/SIP/FW gaps)", "P1 Action Items (Gatekeeper gaps)",
                      "P0 Not Reported (FV/SIP/FW values)", "P1 Not Reported (Gatekeeper values)"] {
            XCTAssertNotNil(value(label, in: off), label)
            XCTAssertEqual(value(label, in: on), value(label, in: off), label)
        }
        let kept = try summary(config: self.on)
        XCTAssertEqual(value("P0 Action Items (FV/SIP/FW gaps)", in: on),
                       "\(try XCTUnwrap(kept.actionItemsP0))")
    }

    func testTheStaleTiersCountTheKeptMacsOnly() throws {
        let rows = try tab("Executive Summary", config: on)
        let tiers = ["Recent (0\u{2013}30d)", "Stale \u{2014} Offline (31\u{2013}90d)",
                     "Stale \u{2014} Inactive (91\u{2013}180d)", "Stale \u{2014} Dormant (180d+)"]
        XCTAssertEqual(tiers.compactMap { value($0, in: rows).flatMap(Int.init) }.reduce(0, +), 26)
        let kept = try summary(config: on)
        let stale = tiers.dropFirst().compactMap { value($0, in: rows).flatMap(Int.init) }
            .reduce(0, +)
        XCTAssertEqual(stale, kept.staleCount)
    }

    // MARK: Tabs

    func testTheMacTabsCountTheKeptMacsAndNameWhatWasLeftOut() throws {
        let active = try tab("Active Devices", config: on)
        XCTAssertEqual(value("Total Computers", in: active), "26")
        XCTAssertEqual(value("Unmanaged Left Out", in: active), "4")
        XCTAssertNil(value("Managed", in: active))
        XCTAssertNil(value("Unmanaged", in: active), "no measured 0 unmanaged")

        let posture = try tab("Compliance Posture", config: on)
        XCTAssertEqual(value("Unmanaged Left Out", in: posture), "4")
        XCTAssertNil(value("Device Compliance (managed %)", in: posture))
        XCTAssertEqual(value("Firewall Enabled", in: posture), "12 (46.2%)")

        let security = try tab("Security Posture", config: on)
        XCTAssertEqual(value("Total Computers", in: security), "26")
        XCTAssertEqual(value("SIP Enabled", in: security), "25 (96.2%)")

        let checkin = try tab("Check-in Health", config: on)
        XCTAssertEqual(value("Total Computers", in: checkin), "26")

        let compliance = dataRows(try tab("Device Compliance", config: on), after: "Name")
        XCTAssertEqual(compliance.count, 26)
        XCTAssertNil(compliance.first { $0.first == "Fleet-Mac-01" })
    }

    func testWithTheSwitchOffTheSameTabsKeepTheManagedRows() throws {
        let active = try tab("Active Devices")
        XCTAssertEqual(value("Total Computers", in: active), "30")
        XCTAssertEqual(value("Unmanaged", in: active), "6", "Macs 1-4 false, 5 and 6 unknown")
        XCTAssertNil(value("Unmanaged Left Out", in: active))
        XCTAssertNotNil(value("Device Compliance (managed %)", in: try tab("Compliance Posture")))
        XCTAssertEqual(value("Managed Devices", in: try tab("Executive Summary")), "24")
    }

    func testTheContactDetailKeepsAMacWithNoBinaryEvenWhenItIsUnmanaged() throws {
        let off = dataRows(try tab("Check-in Health"), after: "Name").compactMap(\.first)
        let on = dataRows(try tab("Check-in Health", config: on), after: "Name").compactMap(\.first)
        XCTAssertTrue(off.contains("Fleet-Mac-01"), "an unmanaged Mac that is overdue is listed")
        XCTAssertFalse(on.contains("Fleet-Mac-01"))
        XCTAssertTrue(on.contains("Fleet-Mac-03"), "unmanaged and never checked in: still listed")
        XCTAssertTrue(on.contains("Fleet-Mac-10"))
    }

    func testTheMobileTabsCountTheKeptDevicesAndNameWhatWasLeftOut() throws {
        let inventory = try tab("Mobile Inventory", config: on)
        XCTAssertEqual(value("Total Mobile Devices", in: inventory), "8")
        XCTAssertEqual(value("Unmanaged Left Out", in: inventory), "2")
        XCTAssertNil(value("Unmanaged", in: inventory))
        XCTAssertEqual(dataRows(inventory, after: "Jamf Pro ID").count, 8)
        let fleet = try tab("Mobile Fleet Summary", config: on)
        XCTAssertEqual(value("Inventory Rows Returned", in: fleet), "8")
        XCTAssertEqual(value("Unmanaged Rows Left Out", in: fleet), "2")
        let supervision = dataRows(try tab("Mobile Supervision Status", config: on),
                                   after: "Device Family")
        XCTAssertEqual(supervision.compactMap { Int($0[1]) }.reduce(0, +), 8)
        XCTAssertEqual(value("Total Mobile Devices", in: try tab("Mobile Inventory")), "10")
        XCTAssertEqual(try summary(config: on).mobileDeviceCount, 8)
    }

    // MARK: Unfiltered

    func testWhatTheScopeDoesNotCountIsTheSameWithTheSwitchOnAndOff() throws {
        // The caption the switch puts under a title says these figures count every device; it is
        // the page's one line about the setting, so it is not a figure that differs.
        // The caption takes the place of a blank row (a cell wider), so it reads as that row.
        func figures(_ rows: [[String]]?) -> [[String]]? {
            rows?.map {
                $0.first?.hasPrefix("\"These figures count every device") == true
                    || $0.allSatisfy(\.isEmpty) ? [""] : $0
            }
        }
        for name in ["Management Health", "EA Coverage", "Fleet Overview", "Cover"] {
            let off = figures(try tab(name))
            // The Cover alone carries the scope note row.
            let on = figures(try tab(name, config: on))?.filter { $0.first != "Unmanaged Devices" }
            XCTAssertNotNil(off, name)
            XCTAssertEqual(on, off, name)
        }
    }

    func testFleetDriftCountsAMacThatWentUnmanagedAsLeftScopeNotDeparted() throws {
        // Yesterday's snapshot is the fixture; today's has Mac 15 unmanaged.
        try install("computers", object: try fixture("computers"), hoursAgo: 30)
        var today = try XCTUnwrap(fixture("computers") as? [[String: Any]])
        var general = today[14]["general"] as? [String: Any] ?? [:]
        general["remoteManagement"] = ["managed": false]
        today[14]["general"] = general
        try install("computers", object: today, hoursAgo: 1)
        func listed(_ title: String, _ yaml: String?) throws -> [String]? {
            let rows = try XCTUnwrap(tab("Fleet Drift", config: yaml))
            guard let at = rows.firstIndex(where: { $0.first == title }) else { return nil }
            return rows[(at + 2)...].prefix { $0.first?.isEmpty == false }.compactMap(\.first)
        }
        let off = try XCTUnwrap(listed("Departed Devices", nil))
        XCTAssertFalse(off.contains("Fleet-Mac-15"), "still counted when nothing is left out")
        XCTAssertNil(try listed("Left Scope (now unmanaged)", nil), "no section with the switch off")
        XCTAssertFalse(try XCTUnwrap(listed("Departed Devices", on)).contains("Fleet-Mac-15"),
                       "the Mac is still enrolled: it was not removed")
        XCTAssertEqual(try listed("Left Scope (now unmanaged)", on), ["Fleet-Mac-15"])
    }

    /// A Mac returns to the count when its flag turns managed or goes unreadable, so the section
    /// says only that it is back in scope, not why.
    func testFleetDriftTitlesTheReturnedMacsSectionBackInScope() throws {
        var yesterday = try XCTUnwrap(fixture("computers") as? [[String: Any]])
        var general = yesterday[14]["general"] as? [String: Any] ?? [:]
        general["remoteManagement"] = ["managed": false]
        yesterday[14]["general"] = general
        try install("computers", object: yesterday, hoursAgo: 30)
        try install("computers", object: try fixture("computers"), hoursAgo: 1)
        let rows = try XCTUnwrap(tab("Fleet Drift", config: on))
        func listed(_ title: String) -> [String]? {
            guard let at = rows.firstIndex(where: { $0.first == title }) else { return nil }
            return rows[(at + 2)...].prefix { $0.first?.isEmpty == false }.compactMap(\.first)
        }
        XCTAssertEqual(listed("Back in Scope"), ["Fleet-Mac-15"])
        XCTAssertNil(listed("Back in Scope (managed again)"), "the old title is gone")
    }

    /// Mac 5 has no flag in `computers`, so only the compliance file can leave it out: the tab
    /// counts it by the summary's membership, as the change counts and the drill-down do.
    func testFleetDriftLeavesOutAMacOnlyTheComplianceFlagLeavesOut() throws {
        try install("computers", object: try fixture("computers"), hoursAgo: 30)
        try install("device-compliance", object: try fixture("device-compliance"), hoursAgo: 30)
        var compliance = try XCTUnwrap(fixture("device-compliance") as? [[String: Any]])
        XCTAssertEqual(compliance[4]["serial"] as? String, "FXTR0205FS")
        compliance[4]["managed"] = false
        try install("device-compliance", object: compliance, hoursAgo: 1)
        let rows = try XCTUnwrap(tab("Fleet Drift", config: on))
        func listed(_ title: String) -> [String]? {
            guard let at = rows.firstIndex(where: { $0.first == title }) else { return nil }
            return rows[(at + 2)...].prefix { $0.first?.isEmpty == false }.compactMap(\.first)
        }
        XCTAssertEqual(listed("Left Scope (now unmanaged)"), ["Fleet-Mac-05"])
        XCTAssertFalse(try XCTUnwrap(listed("Departed Devices")).contains("Fleet-Mac-05"),
                       "the Mac is still enrolled: the compliance flag moved it out of the count")
    }

    /// A day with no compliance file is keyed by its `computers` rows alone: the tab says which
    /// day, so a Mac that shows under Left Scope for that reason alone is not a surprise.
    func testFleetDriftSaysWhichDayHadNoComplianceFileToKeyIt() throws {
        try install("computers", object: try fixture("computers"), hoursAgo: 30)
        func note(_ yaml: String?) throws -> String? {
            try XCTUnwrap(tab("Fleet Drift", config: yaml)).joined()
                .first { $0.contains("device-compliance file for that day") }
        }
        let missing = try XCTUnwrap(note(on))
        XCTAssertEqual(
            missing, "Left-out Macs on 2026-12-16 were placed by the computers list alone: "
                + "no readable device-compliance file for that day")
        XCTAssertTrue(missing.contains("2026-12-16"), "the prior day has no compliance file")
        XCTAssertFalse(missing.contains("2026-12-17"), "the current day has one")
        XCTAssertNil(try note(nil), "no note with the switch off")
        try install("device-compliance", object: try fixture("device-compliance"), hoursAgo: 30)
        XCTAssertNil(try note(on), "both days keyed by the summary's membership")
    }

    // MARK: Edges

    func testEveryMacLeftOutIsAMeasuredEmptyTabNotASkippedOne() throws {
        var computers = try XCTUnwrap(fixture("computers") as? [[String: Any]])
        for index in computers.indices {
            var general = computers[index]["general"] as? [String: Any] ?? [:]
            general["remoteManagement"] = ["managed": false]
            computers[index]["general"] = general
        }
        var compliance = try XCTUnwrap(fixture("device-compliance") as? [[String: Any]])
        for index in compliance.indices { compliance[index]["managed"] = false }
        // Macs 7 and 8 share a serial, which the join never guesses (they would stay).
        computers[7]["hardware"] = ["serialNumber": "FXTR0208FS"]
        compliance[7]["serial"] = "FXTR0208FS"
        try install("computers", object: computers, hoursAgo: 0.5)
        try install("device-compliance", object: compliance, hoursAgo: 0.5)
        let active = try tab("Active Devices", config: on)
        XCTAssertEqual(value("Total Computers", in: active), "0")
        XCTAssertEqual(value("Unmanaged Left Out", in: active), "30")
        XCTAssertNotNil(try tab("Device Compliance", config: on), "written, with no rows")
        XCTAssertEqual(value("Total Computers", in: try tab("Executive Summary", config: on)), "0")
    }

    func testAnUnreadableComputersFileCountsEveryMacAndPrintsNoLeftOutCount() throws {
        for kind in ["computers", "device-compliance"] {
            try FileManager.default.removeItem(at: dataDir.appendingPathComponent(kind))
        }
        // Neither source for the keys: the figures stay whole fleet, with no "left out" row.
        let rows = try tab("Executive Summary", config: on)
        XCTAssertEqual(value("Total Computers", in: rows), "30")
        XCTAssertNil(value("Unmanaged Left Out", in: rows))
    }

    func testTheSwitchOffReadsNoSnapshotForTheScope() throws {
        let (dash, _) = try dashboard()
        XCTAssertNil(dash.scopeRun)
        XCTAssertEqual(dash.keptCompliance([]).count, 0)
        XCTAssertEqual(dash.snapshotLoadCounts.reads, 0)
        let (scoped, _) = try dashboard(on)
        XCTAssertNotNil(scoped.scopeRun)
        XCTAssertGreaterThan(scoped.snapshotLoadCounts.reads, 0)
    }
}
