import XCTest
@testable import JamfReports

/// An unreadable `schedules.json` is "the hand-built schedules are unknown", not "no schedules".
/// The list a screen shows comes from `WorkspaceStore.loadScheduleList`, which says why it could
/// not read the hand-built part, and each figure drawn from the list leaves out what it cannot
/// count: a count of 0 beside a banner that says the file cannot be read tells two stories.
final class ScheduleListUnreadableTests: XCTestCase {
    private func storeURL() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("schedule-list-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir.appendingPathComponent("schedules.json")
    }

    private func handBuilt(_ name: String = "nightly") throws -> ScheduleRecord {
        try XCTUnwrap(ScheduleRecord(schedule: Schedule(
            name: name, profile: "alpha", schedule: "Daily 06:20", cadence: "daily",
            mode: .jamfCLIFull, next: "—", last: "—", lastStatus: .ok, artifacts: [],
            enabled: true, tiers: [.refresh, .scan])))
    }

    private var managedPolicy: AutomationPolicy {
        var policy = AutomationPolicy()
        policy.isManaged = true
        return policy
    }

    // MARK: - The read

    func testTheStoreSaysWhyItCouldNotRead() throws {
        let url = try storeURL()
        try Data("not json".utf8).write(to: url)
        let read = ScheduleStore(url: url).loadWithReason()
        XCTAssertEqual(read.records, [])
        XCTAssertEqual(read.unreadable, ScheduleStore.ReadFailure(failure: nil).errorDescription)
        XCTAssertNotNil(read.unreadable)
    }

    func testAMissingFileIsNoSchedulesAndNoReason() throws {
        let read = ScheduleStore(url: try storeURL()).loadWithReason()
        XCTAssertEqual(read.records, [])
        XCTAssertNil(read.unreadable)
    }

    func testAReadableFileGivesItsSchedulesAndNoReason() throws {
        let store = ScheduleStore(url: try storeURL())
        try store.save([try handBuilt()])
        let read = store.loadWithReason()
        XCTAssertEqual(read.records.map(\.name), ["nightly"])
        XCTAssertNil(read.unreadable)
    }

    // MARK: - The list the screens show

    /// The managed schedules still list: only the hand-built part is unknown.
    func testTheListKeepsTheManagedSchedulesAndSaysTheHandBuiltOnesAreMissing() throws {
        let url = try storeURL()
        try Data("not json".utf8).write(to: url)
        let list = WorkspaceStore.loadScheduleList(
            policy: managedPolicy, store: ScheduleStore(url: url), baseProfile: "alpha")
        XCTAssertFalse(list.schedules.isEmpty, "the managed schedules come from the policy")
        XCTAssertNotNil(list.handBuiltUnreadable)
    }

    func testAReadableListHasNoReasonAndLoadSchedulesIsItsSchedules() throws {
        let store = ScheduleStore(url: try storeURL())
        try store.save([try handBuilt()])
        let list = WorkspaceStore.loadScheduleList(
            policy: managedPolicy, store: store, baseProfile: "alpha")
        XCTAssertNil(list.handBuiltUnreadable)
        XCTAssertTrue(list.schedules.contains { $0.name == "nightly" })
        XCTAssertEqual(
            WorkspaceStore.loadSchedules(policy: managedPolicy, store: store, baseProfile: "alpha")
                .map(\.name),
            list.schedules.map(\.name))
    }

    // MARK: - What a screen counts

    func testTheSubtitleDoesNotCountWhatItCannotRead() {
        XCTAssertEqual(
            SchedulesView.subtitle(
                shown: 2, total: 2, enabled: 2, profiles: 1, handBuiltUnreadable: true),
            "Hand-built schedules are not listed: schedules.json could not be read")
        XCTAssertEqual(
            SchedulesView.subtitle(
                shown: 3, total: 3, enabled: 2, profiles: 1, handBuiltUnreadable: false),
            "3 schedules · 2 enabled · across 1 jamf-cli profile")
    }

    func testTheProfilePillsLeaveTheCountOutWhenTheListIsUnknown() {
        XCTAssertEqual(SchedulesView.allPillText(count: 2, handBuiltUnreadable: true), "All")
        XCTAssertEqual(SchedulesView.allPillText(count: 3, handBuiltUnreadable: false), "All · 3")
        // The real screen is empty: it shows only with no managed policy, so no schedule lists.
        XCTAssertEqual(SchedulesView.allPillText(count: 0, handBuiltUnreadable: true), "All")
        XCTAssertEqual(
            SchedulesView.profilePillText(name: "alpha", count: 0, handBuiltUnreadable: true),
            "alpha")
        XCTAssertEqual(
            SchedulesView.profilePillText(name: "alpha", count: 2, handBuiltUnreadable: true),
            "alpha")
        XCTAssertEqual(
            SchedulesView.profilePillText(name: "alpha", count: 2, handBuiltUnreadable: false),
            "alpha · 2")
    }

    func testTheAccessibilityLabelsDoNotCountWhenTheListIsUnknown() {
        XCTAssertEqual(
            SchedulesView.showAllLabel(count: 2, handBuiltUnreadable: true), "Show all profiles")
        XCTAssertEqual(
            SchedulesView.showAllLabel(count: 1, handBuiltUnreadable: false),
            "Show all profiles, 1 schedule")
        XCTAssertEqual(
            SchedulesView.filterLabel(name: "alpha", count: 2, handBuiltUnreadable: true),
            "Filter by alpha")
        XCTAssertEqual(
            SchedulesView.filterLabel(name: "alpha", count: 2, handBuiltUnreadable: false),
            "Filter by alpha, 2 schedules")
        XCTAssertEqual(
            SchedulesView.showAllLabel(count: 0, handBuiltUnreadable: true), "Show all profiles")
        XCTAssertEqual(
            SchedulesView.filterLabel(name: "alpha", count: 0, handBuiltUnreadable: true),
            "Filter by alpha")
    }

    func testNextUpDoesNotSayNoneAreEnabledWhenItCannotRead() {
        XCTAssertEqual(
            SchedulesView.noNextUpText(handBuiltUnreadable: false), "No schedules enabled")
        XCTAssertEqual(
            SchedulesView.noNextUpText(handBuiltUnreadable: true),
            "Hand-built schedules are not listed")
    }

    func testTheSidebarShowsNoScheduleCountForAListItCannotRead() {
        func badge(unreadable: Bool) -> String? {
            Sidebar.badgeText(
                for: .schedules, trends: 0, reports: 0, schedules: 2, visibility: TabVisibility(),
                schedulesUnreadable: unreadable)
        }
        XCTAssertEqual(badge(unreadable: false), "2")
        XCTAssertNil(badge(unreadable: true))
    }
}
