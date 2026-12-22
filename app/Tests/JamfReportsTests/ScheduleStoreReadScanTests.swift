import XCTest
@testable import JamfReports

/// A `schedules.json` that cannot be read is not "no schedules". What acts on the answer
/// (registering or unregistering the background item, a write, a merge plan, the tick) reads
/// through `ScheduleStore.read()`, which throws. The sites below read through `loadOrEmpty()`
/// or `loadSchedules`, which list nothing for an unreadable file: each is a screen or a figure
/// built from the list, never a decision to remove or skip anything. A count must equal its
/// allowance: a new site decides which side it is on, and is listed here with its reason.
final class ScheduleStoreReadScanTests: XCTestCase {
    private static let sources = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Sources/JamfReports", isDirectory: true)

    private static let emptyReads = try! NSRegularExpression(
        pattern: #"\.loadOrEmpty\(\)|(?<!func )loadSchedules\(|readLogged\(\)\s*\?\?|try\?[^\n]*\.read\(\)"#)

    static func emptyReadSites(in source: String) -> Int {
        source.split(separator: "\n", omittingEmptySubsequences: false).filter {
            let line = String($0)
            return emptyReads.firstMatch(
                in: line, range: NSRange(location: 0, length: line.utf16.count)) != nil
        }.count
    }

    func testTheScanSeesBothFormsAndNotTheDefinitions() {
        XCTAssertEqual(Self.emptyReadSites(in: "let a = ScheduleStore().loadOrEmpty()"), 1)
        XCTAssertEqual(Self.emptyReadSites(in: "let a = WorkspaceStore.loadSchedules(base: p)"), 1)
        XCTAssertEqual(Self.emptyReadSites(in: "static func loadSchedules(policy: P)"), 0)
        XCTAssertEqual(Self.emptyReadSites(in: "func loadOrEmpty() -> [ScheduleRecord]"), 0)
        XCTAssertEqual(Self.emptyReadSites(in: "let a = try ScheduleStore().read()"), 0)
        // The other two ways to turn an unreadable file into an empty list.
        XCTAssertEqual(Self.emptyReadSites(in: "let a = store.readLogged() ?? []"), 1)
        XCTAssertEqual(Self.emptyReadSites(in: "let a = (try? store.read()) ?? []"), 1)
        XCTAssertEqual(Self.emptyReadSites(in: "let a = store.readLogged()"), 0)
    }

    private static let allowed: [String: Int] = [
        // `loadOrEmpty` itself, the one place the logged read becomes an empty list.
        "Services/ScheduleStore.swift": 1,
        // The health pass: an unreadable store wants nothing here and the failure is logged;
        // the registration step reads through `currentWantsTicker`, which returns nil.
        "Services/WorkspaceStore+Automation.swift": 1,
        // Groups the schedules by workspace for a screen.
        "Services/ProfileService.swift": 1,
        // `loadSchedules` itself (the list the app and the CLI show), its three callers in the
        // store, and the demo cleanup, which has nothing to remove from a list it cannot read.
        "Services/WorkspaceStore.swift": 5,
        // Whether a backup schedule has run on this Mac: `ProBackup.plan` keeps Jamf Pro backups
        // on synced storage for a workspace that relied on them. An unreadable store counts as
        // no history, which asks the user to choose (a skip that says so) and never runs or
        // deletes a backup unasked; the failure is logged.
        "Services/BackupMaintenance.swift": 1,
        // The overdue digest's list: an unreadable store leaves hand-built schedules out of it
        // (logged here, and the tick records the failure that wake).
        "App/HeadlessRun.swift": 1,
        // `schedules run` reads the store first and stops with the reason when it cannot.
        "CLI/ScheduleCommands.swift": 1,
        // Whether a schedule covers the workspace, for a card, and the ticker-off banner's
        // input in the Automation screen (the failure is logged).
        "Views/OverviewView.swift": 1,
        "Views/SchoolOverviewView.swift": 1,
        "Views/AutomationView.swift": 1,
    ]

    func testNoSiteReadsTheStoreAsEmptyWithoutAReason() throws {
        let files = try XCTUnwrap(FileManager.default.enumerator(
            at: Self.sources, includingPropertiesForKeys: nil))
        var found: [String: Int] = [:]
        for case let url as URL in files where url.pathExtension == "swift" {
            let count = Self.emptyReadSites(in: try String(contentsOf: url, encoding: .utf8))
            if count > 0 { found[String(url.path.dropFirst(Self.sources.path.count + 1))] = count }
        }
        XCTAssertEqual(found, Self.allowed)
    }
}
