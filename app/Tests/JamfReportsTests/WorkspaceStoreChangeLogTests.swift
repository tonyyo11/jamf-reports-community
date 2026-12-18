import XCTest
@testable import JamfReports

/// The change log reader on `WorkspaceStore` (change log step 10): lazy by month, dropped by a
/// collect, and fed by the demo's fixed lines in demo mode.
@MainActor
final class WorkspaceStoreChangeLogTests: XCTestCase {

    private nonisolated(unsafe) var root: URL!
    private nonisolated var fm: FileManager { .default }

    override func setUpWithError() throws {
        root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("jrc-wscl-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        root = root.resolvingSymlinksInPath()
    }

    override func tearDownWithError() throws { try? fm.removeItem(at: root) }

    // MARK: - Helpers

    private func diskReader(_ lines: [ChangeLogLine]) throws -> ChangeLogReader {
        let data = root.appendingPathComponent("data", isDirectory: true)
        try fm.createDirectory(at: data, withIntermediateDirectories: true)
        let store = ChangeLogStore(
            dataDir: data, workspace: "prod", root: root.appendingPathComponent("support"))
        var edits = ChangeLogEdits()
        for line in lines {
            let day: String
            switch line {
            case .day(let line): day = line.d
            case .change(let line): day = line.d
            case .seen(let line): day = line.d
            }
            edits.add[day, default: []].append(line)
        }
        _ = try store.apply(edits)
        return ChangeLogReader(provider: .init(
            months: { store.months() }, lines: { store.lines(month: $0) }, keptDays: { _ in nil }))
    }

    private func compared(_ day: String, prior: String? = nil) -> ChangeLogLine {
        .day(DayLine(
            d: day, s: .jamfProComputer, st: prior == nil ? .baseline : .compared, by: .collect,
            file: "f", prior: prior))
    }

    private func change(_ day: String, _ key: String = "udid:a") -> ChangeLogLine {
        .change(ChangeLine(d: day, s: .jamfProComputer, k: key, f: .os, a: "1", b: "2"))
    }

    private func macKey(_ name: String) throws -> String {
        let record = try XCTUnwrap(DemoData.fleetInventory.devices.first { $0.name == name })
        return FleetDeviceConverters.key(mac: record)
    }

    // MARK: - The reader

    func testATimelineReadsOnlyTheMonthsItNeeds() async throws {
        let months = ["2026-08", "2026-09", "2026-10", "2026-11", "2026-12"]
        var lines: [ChangeLogLine] = []
        var prior: String?
        for month in months {
            for day in ["01", "02"] {
                lines.append(compared("\(month)-\(day)", prior: prior))
                lines.append(change("\(month)-\(day)"))
                prior = "\(month)-\(day)"
            }
        }
        let reader = try diskReader(lines)
        let result = await reader.timeline(for: "udid:a", source: .jamfProComputer, limit: 2)
        XCTAssertEqual(result.days.first?.day, "2026-12-02")
        XCTAssertEqual(result.shown, 2)
        XCTAssertEqual(result.historyFrom, "2026-08-01", "the oldest month always answers this")
        let reads = await reader.reads()
        XCTAssertLessThan(reads, months.count, "five months were not all read for two lines")
        let all = await reader.timeline(for: "udid:a", source: .jamfProComputer, limit: nil)
        XCTAssertEqual(all.total, 11, "ten changes and the first recorded day")
    }

    func testTheChangedMatchReadsTheWindowsMonthsAndKeepsTheDayBefore() async throws {
        var lines: [ChangeLogLine] = [compared("2026-11-30"), compared("2026-12-01", prior: "2026-11-30"),
                                      compared("2026-12-08", prior: "2026-12-01")]
        lines += [change("2026-12-01", "udid:old"), change("2026-12-08", "udid:new")]
        let reader = try diskReader(lines)
        let seven = await reader.changed(window: .days7, fact: nil)
        XCTAssertEqual(seven.keys, ["udid:new"], "12-01 is 7 days before 12-08, outside days7")
        let thirty = await reader.changed(window: .days30, fact: nil)
        XCTAssertEqual(thirty.keys, ["udid:old", "udid:new"])
        XCTAssertEqual(thirty.firstDay[.jamfProComputer], "2026-11-30")
        XCTAssertEqual(thirty.newestDay[.jamfProComputer], "2026-12-08")
    }

    // MARK: - On the workspace

    func testCollectingAndTheDemoToggleDropTheReader() async {
        let workspace = WorkspaceStore(demoMode: true)
        let first = workspace.changeLogReader()
        XCTAssertNotNil(first)
        XCTAssertTrue(first === workspace.changeLogReader(), "one reader until something drops it")
        workspace.dropChangeLogReader()
        XCTAssertFalse(first === workspace.changeLogReader())
        let again = workspace.changeLogReader()
        await workspace.loadFleetDevices()
        XCTAssertFalse(again === workspace.changeLogReader(), "a device load drops it")
    }

    func testTheDemoReaderReadsNoDiskAndHoldsTheStoriesItClaims() async throws {
        let workspace = WorkspaceStore(demoMode: true)
        let reader = try XCTUnwrap(workspace.changeLogReader())
        let summary = await reader.summary()
        XCTAssertEqual(summary.newestDay[.jamfProComputer], ChangeLogLine.dayString(DemoData.referenceDate))
        XCTAssertEqual(summary.firstDay[.jamfProComputer], DemoData.changeLogDays.first)

        let js = await reader.timeline(
            for: try macKey("MERIDIAN-JS-MBP"), source: .jamfProComputer, limit: nil)
        XCTAssertEqual(js.reversals[.fileVault], ["2026-04-09"])
        XCTAssertTrue(js.days.flatMap(\.items).contains {
            if case .change(.os, "15.3.2", "15.4", let rollout?, _) = $0 { rollout >= 20 }
            else { false }
        }, "the OS rollout names its fleet count")
        XCTAssertTrue(js.days.contains { $0.rebuilt }, "days before the rollout day were rebuilt")
        XCTAssertTrue(js.days.flatMap(\.items).contains {
            if case .noCollect = $0 { true } else { false }
        })
        XCTAssertTrue(js.days.flatMap(\.items).contains {
            if case .notCompared("too_large") = $0 { true } else { false }
        })

        let lv = await reader.timeline(
            for: try macKey("MERIDIAN-LV-MBA"), source: .jamfProComputer, limit: nil)
        XCTAssertEqual(lv.days.first?.provisional, true, "the newest day's change is provisional")
        XCTAssertEqual(lv.latest[.fileVault], FleetDevice.off, "this Mac reads Not Enabled")
    }

    func testTheDemoChangesAgreeWithTheDemoDevices() async throws {
        let workspace = WorkspaceStore(demoMode: true)
        await workspace.loadFleetDevices()
        let reader = try XCTUnwrap(workspace.changeLogReader())
        var checked = 0
        for device in workspace.fleetDevices.devices where device.source == .jamfProComputer {
            let result = await reader.timeline(for: device.key, source: .jamfProComputer, limit: nil)
            for (fact, value) in result.latest {
                guard let fact = DeviceFact(rawValue: fact.rawValue) else {
                    if fact == .os { XCTAssertEqual(OSVersionName.normalized(device.osVersion ?? ""), value) }
                    if fact == .name { XCTAssertEqual(device.name, value) }
                    if fact == .user { XCTAssertEqual(device.user, value) }
                    checked += 1
                    continue
                }
                XCTAssertEqual(device.readings[fact]?.value, value, "\(device.name ?? "") \(fact)")
                checked += 1
            }
        }
        XCTAssertGreaterThan(checked, 30)
    }
}
