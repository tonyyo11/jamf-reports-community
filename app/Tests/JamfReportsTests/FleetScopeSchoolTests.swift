import Foundation
import XCTest
@testable import JamfReports

/// A Jamf School workspace under `devices.exclude_unmanaged` (spec Decision 11), over
/// `SchoolScopeFleet`: 6 Macs of which 2 are unmanaged and 1 has no flag, 6 mobile devices of
/// which 1 is unmanaged and 1 has no flag, one unmanaged device with no platform word, and one
/// trashed unmanaged Mac. The summary, the workbook's device tabs, the Overview tiles and the
/// Devices list count the same devices; users and the scan targets do not follow the scope.
@MainActor
final class FleetScopeSchoolTests: XCTestCase {
    private nonisolated(unsafe) var root: URL!
    private nonisolated(unsafe) var dataDir: URL!
    private nonisolated(unsafe) var summariesDir: URL!
    private static let on = FleetScope(excludesUnmanaged: true)

    override func setUpWithError() throws {
        try super.setUpWithError()
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("JRC-SchoolScope-\(UUID().uuidString)", isDirectory: true)
        dataDir = root.appendingPathComponent("data", isDirectory: true)
        summariesDir = root.appendingPathComponent("summaries", isDirectory: true)
        try FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true)
        // After the 09:00 check-ins, so no zone's clock change moves an age across a whole day.
        try SchoolScopeFleet.write(into: dataDir, stamp: "20261217T120000")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
        try super.tearDownWithError()
    }

    private var snapshot: SchoolFleetService.Snapshot {
        SchoolFleetService.devicesSnapshot(
            rows: SchoolScopeFleet.devices, date: SchoolScopeFleet.day)
    }

    private func summary(
        _ snapshot: SchoolFleetService.Snapshot? = nil, scope: FleetScope
    ) throws -> DailySummary {
        try XCTUnwrap(ReportEngine.schoolSummary(
            from: snapshot ?? self.snapshot, date: "2026-12-17", staleDays: 30,
            now: SchoolScopeFleet.day, scope: scope,
            collectionSources: [SchoolFleetService.devicesKind: "live"], collectedByHost: nil))
    }

    // MARK: Snapshot

    func testTheSnapshotKeepsEveryDeviceNotMarkedUnmanagedAndCountsEachPopulation() {
        let scoped = snapshot.scoped(by: Self.on)
        XCTAssertEqual(snapshot.devices.count, 13, "the trashed Mac is already apart")
        XCTAssertEqual(scoped.snapshot.devices.count, 9)
        XCTAssertFalse(scoped.snapshot.devices.contains { $0.isManaged == false })
        XCTAssertEqual(scoped.macs, .init(keyed: true, leftOut: 2, unknown: 1))
        XCTAssertEqual(scoped.mobile, .init(keyed: true, leftOut: 1, unknown: 1))
        XCTAssertEqual(scoped.leftOut, 4, "the unmanaged device with no platform word counts too")
    }

    func testTheOverviewNoteCountsMacsAndMobileApart() {
        let note = snapshot.scoped(by: Self.on).scopeNote
        XCTAssertEqual(note.macsLeftOut, 2)
        XCTAssertEqual(note.mobileLeftOut, 1)
        XCTAssertEqual(note.macsUnknown, 1)
        XCTAssertEqual(note.mobileUnknown, 1)
        XCTAssertFalse(note.mobileUncounted)
        let noFlag = SchoolFleetService.devicesSnapshot(
            rows: (1...2).map { SchoolRows.device($0, ["os": "iPadOS 18.1"], omitting: ["isManaged"]) },
            date: SchoolScopeFleet.day).scoped(by: Self.on).scopeNote
        XCTAssertTrue(noFlag.macsAbsent)
        XCTAssertTrue(noFlag.mobileUncounted)
        XCTAssertTrue(noFlag.englishText.contains("Unmanaged mobile devices could not be counted"))
    }

    func testTheSwitchOffReturnsTheSnapshotAndCountsNothingLeftOut() {
        let scoped = snapshot.scoped(by: .whole)
        XCTAssertEqual(scoped.snapshot, snapshot)
        XCTAssertEqual(scoped.macs, .init())
        XCTAssertNil(scoped.leftOut)
    }

    func testAPopulationWhoseDevicesReportNoFlagIsNotCountedAsZeroLeftOut() {
        let rows = (1...3).map {
            SchoolRows.device($0, ["os": "macOS 26.6.2"], omitting: ["isManaged"])
        } + [SchoolRows.device(4, ["os": "iPadOS 18.1", "isManaged": false])]
        let scoped = SchoolFleetService.devicesSnapshot(rows: rows, date: SchoolScopeFleet.day)
            .scoped(by: Self.on)
        XCTAssertEqual(scoped.macs, .init(keyed: false, leftOut: nil, unknown: 3))
        XCTAssertEqual(scoped.mobile, .init(keyed: true, leftOut: 1, unknown: 0))
        XCTAssertEqual(scoped.snapshot.devices.count, 3)
    }

    // MARK: Summary

    func testTheSummaryCountsTheKeptMacsAndMobileDevicesAndRecordsTheMarker() throws {
        let kept = try summary(scope: Self.on)
        let whole = try summary(scope: .whole)
        XCTAssertEqual(whole.totalDevices, 6)
        XCTAssertEqual(whole.mobileDeviceCount, 6)
        XCTAssertNil(whole.fleetScope, "switch off writes no marker")

        XCTAssertEqual(kept.totalDevices, 4)
        XCTAssertEqual(kept.mobileDeviceCount, 5)
        XCTAssertEqual(kept.staleCount, 1, "Mac 2; the unmanaged stale Mac is left out")
        XCTAssertEqual(kept.mobile?.devices, 5)
        XCTAssertEqual(kept.mobile?.unmanaged, 0, "built over kept devices")
        XCTAssertEqual(kept.fleetScope, RecordedFleetScope(
            key: RecordedFleetScope.unmanagedOut, macsKey: RecordedFleetScope.unmanagedOut,
            mobileKey: RecordedFleetScope.unmanagedOut, macsBase: "school-devices",
            securityWholeFleet: false, macsLeftOut: 2, mobileLeftOut: 1, macsUnknown: 1,
            mobileUnknown: 1))
        XCTAssertEqual(
            kept.osVersionCounts?.filter { $0.key.hasPrefix("macOS") }.values.reduce(0, +), 4,
            "the OS maps count the kept Macs")
    }

    func testAFleetWithEveryDeviceUnmanagedIsAMeasuredDayNotAMissingOne() throws {
        let rows = [
            SchoolRows.device(1, ["os": "macOS 26.6.2", "isManaged": false]),
            SchoolRows.device(2, ["os": "iPadOS 18.1", "isManaged": false]),
        ]
        let all = SchoolFleetService.devicesSnapshot(rows: rows, date: SchoolScopeFleet.day)
        let kept = try summary(all, scope: Self.on)
        XCTAssertEqual(kept.totalDevices, 0)
        XCTAssertNil(kept.staleCount, "no Mac is counted, so no Mac figure")
        XCTAssertEqual(kept.mobileDeviceCount, 0, "measured zero, not absent")
        XCTAssertNil(kept.mobile)
        XCTAssertEqual(kept.fleetScope?.macsLeftOut, 1)
        XCTAssertEqual(kept.fleetScope?.mobileLeftOut, 1)
        XCTAssertNil(ReportEngine.schoolSummary(
            from: .init(), date: "2026-12-17", staleDays: 30, now: SchoolScopeFleet.day,
            scope: Self.on, collectionSources: nil, collectedByHost: nil),
            "no device at all is still no summary")
    }

    func testAnUnreadableConfigMarksTheDayUncounted() throws {
        var unreadable = FleetScope.whole
        unreadable.unreadable = true
        let day = try summary(scope: unreadable)
        let whole = try summary(scope: .whole)
        XCTAssertEqual(day.totalDevices, whole.totalDevices, "every device is counted")
        XCTAssertEqual(day.fleetScope, RecordedFleetScope(key: nil))
        XCTAssertNil(whole.fleetScope)
        XCTAssertEqual(
            day.scopeNote?.sentences.first, "Unmanaged Macs could not be counted this run.")
    }

    func testAFleetWhoseDevicesReportNoFlagKeepsEveryDeviceUnderAnUnkeyedMarker() throws {
        let rows = [SchoolRows.device(1, ["os": "macOS 26.6.2"], omitting: ["isManaged"])]
        let kept = try summary(
            SchoolFleetService.devicesSnapshot(rows: rows, date: SchoolScopeFleet.day),
            scope: Self.on)
        XCTAssertEqual(kept.totalDevices, 1)
        XCTAssertNil(kept.fleetScope?.macsKey, "could not be scoped: its own basis")
        XCTAssertNil(kept.fleetScope?.macsLeftOut)
        XCTAssertNil(kept.fleetScope?.key)
        XCTAssertEqual(kept.scopeBasis(.macs), DailySummary.uncountedScope)
    }

    func testTheWriterRecordsTheMarkerOnlyWithTheSwitchOn() throws {
        func written(scope: FleetScope) throws -> DailySummary {
            try? FileManager.default.removeItem(at: summariesDir)
            XCTAssertEqual(
                ReportEngine.writeSchoolSummary(
                    dataDir: dataDir, summariesDir: summariesDir,
                    landedKinds: [SchoolFleetService.devicesKind], staleDays: 30, scope: scope,
                    day: SchoolScopeFleet.day, onLine: { _ in }),
                .wrote)
            return try SummaryJSONParser.decode(Data(contentsOf: summariesDir.appendingPathComponent(
                "summary_\(SummaryJSONParser.dateFormatter.string(from: SchoolScopeFleet.day)).json")))
        }
        XCTAssertEqual(try written(scope: Self.on).totalDevices, 4)
        XCTAssertNotNil(try written(scope: Self.on).fleetScope)
        XCTAssertEqual(try written(scope: .whole).totalDevices, 6)
        XCTAssertNil(try written(scope: .whole).fleetScope)
    }

    func testBackfilledHistoryCountsTheWholeFleetAndCarriesNoMarker() throws {
        let written = ReportEngine.backfillSchoolSummaries(
            dataDir: dataDir, summariesDir: summariesDir, staleDays: 30,
            now: SchoolScopeFleet.day.addingTimeInterval(86_400), onLine: { _ in })
        XCTAssertEqual(written.written, 1)
        let file = try XCTUnwrap(FileManager.default.contentsOfDirectory(
            at: summariesDir, includingPropertiesForKeys: nil).first)
        let backfilled = try SummaryJSONParser.decode(Data(contentsOf: file))
        XCTAssertEqual(backfilled.totalDevices, 6)
        XCTAssertNil(backfilled.fleetScope)
    }

    /// A School day stores no whole-fleet count: its kept Macs plus the Macs it left out are the
    /// whole fleet, which is what an agent share would divide by, and an unscoped day is its total.
    func testASchoolDayReadsItsWholeFleetFromTheKeptAndLeftOutMacs() throws {
        let kept = try summary(scope: Self.on)
        let marker = try XCTUnwrap(kept.fleetScope)
        XCTAssertNil(marker.macsWholeFleet)
        XCTAssertEqual(marker.macsBase, SchoolFleetService.devicesKind)
        XCTAssertEqual(marker.macsLeftOut, 2)
        XCTAssertEqual(kept.totalDevices, 4, "6 Macs less the 2 marked unmanaged")
        XCTAssertEqual(OverviewLiveDataLoader.wholeFleetMacs(of: kept), 6)
        XCTAssertEqual(OverviewLiveDataLoader.wholeFleetMacs(of: kept, overviewUnmanaged: 9), 6)
        let whole = try summary(scope: .whole)
        XCTAssertNil(whole.fleetScope)
        XCTAssertEqual(OverviewLiveDataLoader.wholeFleetMacs(of: whole), whole.totalDevices)
    }

    func testTheDemoDistrictSummaryFollowsTheScopeToo() throws {
        let whole = try XCTUnwrap(DemoData.schoolSummary(scope: .whole))
        let kept = try XCTUnwrap(DemoData.schoolSummary(scope: Self.on))
        XCTAssertEqual(whole.totalDevices, DemoData.schoolMacCount)
        let macsLeftOut = try XCTUnwrap(kept.fleetScope?.macsLeftOut)
        XCTAssertGreaterThan(macsLeftOut, 0)
        XCTAssertEqual(kept.totalDevices, DemoData.schoolMacCount - macsLeftOut)
        XCTAssertEqual(
            kept.mobileDeviceCount,
            (whole.mobileDeviceCount ?? 0) - (kept.fleetScope?.mobileLeftOut ?? 0))
        XCTAssertNil(DemoData.schoolSummary(scope: .whole)?.fleetScope)
    }

    // MARK: Workbook

    private func workbook(exclude: Bool) throws -> Workbook {
        let config = try ConfigLoader.loadFromString(
            exclude ? "devices:\n  exclude_unmanaged: true\n" : "")
        let book = Workbook()
        let dashboard = SchoolDashboard(
            config: config, dataDir: dataDir, workbook: book, now: SchoolScopeFleet.day)
        for (_, write) in dashboard.sheetPlan { try? write() }
        return book
    }

    private func cells(_ name: String, in book: Workbook) -> [String] {
        (book.sheet(named: name)?.dedupedCells ?? []).map {
            switch $0.value {
            case .string(let s): s
            case .int(let i): "\(i)"
            default: ""
            }
        }
    }

    func testTheDeviceTabsListAndCountTheKeptDevicesAndTheUsersTabKeepsEveryUser() throws {
        let book = try workbook(exclude: true)
        let inventory = cells("Device Inventory", in: book)
        for left in ["Lab Mac 3", "Lab Mac 4", "Cart iPad 10", "No platform"] {
            XCTAssertFalse(inventory.contains(left), "\(left) is unmanaged")
        }
        for kept in ["Lab Mac 1", "Lab Mac 5", "Cart iPad 12"] {
            XCTAssertTrue(inventory.contains(kept), "\(kept) is managed or unknown")
        }
        XCTAssertFalse(cells("Stale Devices", in: book).contains("Lab Mac 3"))
        XCTAssertTrue(cells("Stale Devices", in: book).contains("Lab Mac 2"))

        let status = cells("Device Status", in: book)
        func figure(_ label: String) throws -> String {
            try XCTUnwrap(status.firstIndex(of: label).map { status[$0 + 1] }, label)
        }
        XCTAssertEqual(try figure("Total Devices"), "9")
        XCTAssertEqual(try figure("Unmanaged Left Out"), "4")
        XCTAssertFalse(status.contains("Unmanaged"), "a measured 0 would read as every device managed")
        XCTAssertEqual(try figure("In Trash (not counted above)"), "1")

        let versions = cells("OS Versions", in: book)
        XCTAssertEqual(try XCTUnwrap(versions.firstIndex(of: "macOS 26").map { versions[$0 + 1] }), "4")
        XCTAssertEqual(cells("Users", in: book).filter { $0.hasPrefix("school-user-") }.count, 4,
                       "users have no managed state; only the trashed one is apart")
    }

    func testTheDeviceTabsSayWhatWasLeftOutMacsAndMobileApartAndTheUsersTabSaysNothing() throws {
        let note = "2 unmanaged Macs are left out of these figures. "
            + "1 Mac reports no managed state and is counted. "
            + "1 unmanaged mobile device is left out of these figures. "
            + "1 mobile device reports no managed state and is counted. "
            + "1 unmanaged device of no known platform is left out of these figures."
        let book = try workbook(exclude: true)
        for tab in ["Device Inventory", "OS Versions", "Device Status", "Stale Devices"] {
            XCTAssertTrue(cells(tab, in: book).contains(note), tab)
        }
        XCTAssertFalse(cells("Users", in: book).contains(note))
        let off = try workbook(exclude: false)
        XCTAssertFalse(cells("Device Inventory", in: off).contains { $0.contains("left out") })
    }

    // MARK: One answer on every surface

    func testTheSummaryTheTilesTheWorkbookAndTheDevicesListCountTheSameDevices() throws {
        let kept = try summary(scope: Self.on)
        let tiles = SchoolTileValues.make(
            snapshot: snapshot, staleDays: 30, now: SchoolScopeFleet.day, scope: Self.on)
        let listed = FleetDeviceStore.schoolDevices(snapshot, locations: [:])
            .filter(Self.on.keeps)
        let book = try workbook(exclude: true)
        let status = cells("Device Status", in: book)
        let workbookTotal = try XCTUnwrap(
            status.firstIndex(of: "Total Devices").flatMap { Int(status[$0 + 1]) })

        // The summary counts Macs and mobile devices apart and leaves the device with no
        // platform word out of both, which the tile, the list and the tab count with the rest.
        let noPlatform = snapshot.scoped(by: Self.on).snapshot.devices
            .filter { $0.platform == "Unknown" }.count
        XCTAssertEqual(kept.totalDevices + (kept.mobileDeviceCount ?? 0) + noPlatform, 9)
        XCTAssertEqual(tiles.total, 9)
        XCTAssertEqual(listed.count, 9)
        XCTAssertEqual(workbookTotal, 9)
        XCTAssertEqual(tiles.stale, listed.filter {
            $0.lastContact.map { SchoolFleetService.isStale(lastCheckin: $0.date, atDays: 30, now: SchoolScopeFleet.day) } ?? false
        }.count)
        XCTAssertEqual(tiles.stale, 3, "Mac 2, iPad 9 and the iPhone: the unmanaged stale ones are out")
    }

    func testTheTilesCountEveryDeviceWithTheSwitchOff() {
        let tiles = SchoolTileValues.make(
            snapshot: snapshot, staleDays: 30, now: SchoolScopeFleet.day)
        XCTAssertEqual(tiles.total, 13)
        XCTAssertEqual(tiles.stale, 5)
        XCTAssertEqual(
            tiles, SchoolTileValues.make(
                snapshot: snapshot, staleDays: 30, now: SchoolScopeFleet.day, scope: .whole))
    }

    // MARK: Protect match

    func testTheProtectMatchLeavesTheUnmanagedSchoolMacsOutOfTheInventory() throws {
        func protectRow(_ serial: String) throws -> ProtectComputerRow {
            let data = try JSONSerialization.data(
                withJSONObject: [["serial": serial, "hostname": "h"]])
            return try XCTUnwrap(JSONDecoder().decode([ProtectComputerRow].self, from: data).first)
        }
        // Mac 1 is managed, Mac 3 is unmanaged; iPad 10 is unmanaged and a mobile device.
        let protect = try ["SCHOOL-SERIAL-001", "SCHOOL-SERIAL-003"].map(protectRow)
        let devices = snapshot.devices
        let whole = ProtectProCorrelation.build(protect: protect, school: devices)
        let kept = ProtectProCorrelation.build(protect: protect, school: devices, scope: Self.on)
        XCTAssertEqual(whole.matched, 2)
        XCTAssertEqual(whole.inventorySize, 13)
        XCTAssertEqual(kept.matched, 1, "the unmanaged Mac is no longer inventory")
        XCTAssertEqual(kept.notInPro.count, 0, "its Protect row is its own, not one no Mac owns")
        XCTAssertEqual(kept.protectCount, 1, "and it is not counted as a Protect Mac here")
        XCTAssertEqual(kept.inventorySize, 11, "two unmanaged Macs out; the unmanaged iPad stays")
    }

    /// A live device list of `null` is an empty list (jamf-cli's empty Go slice), so the scan has
    /// no targets; one that is no list stays unreadable.
    func testTheDeviceScanTargetsReadNullAsNoDevicesAndANumberAsUnreadable() {
        XCTAssertEqual(ReportEngine.schoolScanTargets(listData: Data("null".utf8))?.count, 0)
        XCTAssertNil(ReportEngine.schoolScanTargets(listData: Data("7".utf8)))
        XCTAssertNil(ReportEngine.schoolScanTargets(listData: Data(#"{"a":1}"#.utf8)))
    }

    // MARK: Not scoped

    func testTheDeviceScanTargetsAndTheLoadedUsersAreTheSameWithTheSwitchOnAndOff() throws {
        let list = try XCTUnwrap(try? JSONSerialization.data(withJSONObject: SchoolScopeFleet.devices))
        let targets = try XCTUnwrap(ReportEngine.schoolScanTargets(listData: list))
        XCTAssertEqual(targets.count, 13, "unmanaged devices are scanned; only the trashed one is not")
        XCTAssertEqual(SchoolFleetService.load(dataDir: dataDir).users?.count, 4)
    }
}
