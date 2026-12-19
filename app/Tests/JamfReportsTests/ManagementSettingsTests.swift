import XCTest
@testable import JamfReports

/// The management-settings model: each state `loadFact` gives, the 30-day change rule, and a
/// group whose history was not read.
final class ManagementSettingsTests: XCTestCase {

    private let now = ISO8601Time.parse("2027-04-20T12:00:00Z")!

    private func dataDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-settings-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    /// The fixture's `get`, merged with `history` as the collect hands it to the reduction.
    static func reduced(
        _ group: ManagementSettings.Group, history: Any? = nil, historyError: String? = nil
    ) throws -> Data {
        let kind = group.rawValue
        if group == .logRetention || group == .restrictedSoftware {
            let raw = try Data(
                contentsOf: TestFixtures.dir("server-health/\(kind)-list.json"))
            return try XCTUnwrap(ServerHealthReduction.reduce(kind: kind, payload: raw))
        }
        let get = try JSONSerialization.jsonObject(
            with: Data(contentsOf: TestFixtures.dir("server-health/\(kind)-get.json")))
        let merged: [String: Any] = ["get": get, "history": history ?? NSNull(),
                                     "historyError": historyError ?? NSNull()]
        return try XCTUnwrap(ServerHealthReduction.reduce(
            kind: kind, payload: JSONSerialization.data(withJSONObject: merged)))
    }

    static func land(
        _ data: Data, kind: String, in dir: URL, stamp: String = "20270420T080000"
    ) throws {
        let kindDir = dir.appendingPathComponent(kind, isDirectory: true)
        try FileManager.default.createDirectory(at: kindDir, withIntermediateDirectories: true)
        try data.write(to: kindDir.appendingPathComponent("\(kind)_\(stamp).json"))
    }

    func testEachStateComesFromLoadFact() throws {
        let dir = try dataDir()
        let history = [["date": "2027-04-10T09:30:00.111Z", "username": "x"]]
        try Self.land(try Self.reduced(.sso, history: history), kind: "sso-settings", in: dir)
        let store = StateFileStore(directory: dir.appendingPathComponent("state"))
        store.record(.failed(exitCode: 5), report: "re-enrollment", at: now,
                     cause: FailureCause(kind: .missingPermission, names: ["Read Re-enrollment"],
                                         hint: nil, exitCode: 5))
        let kindDir = dir.appendingPathComponent("log-flushing", isDirectory: true)
        try FileManager.default.createDirectory(at: kindDir, withIntermediateDirectories: true)
        try "nope".write(to: kindDir.appendingPathComponent("log-flushing_20270420T080000.json"),
                         atomically: true, encoding: .utf8)
        let settings = ManagementSettings.load(dataDir: dir, maxCacheAgeHours: nil, now: now)
        let states = Dictionary(uniqueKeysWithValues: settings.groups.map { ($0.group, $0) })
        let sso = try XCTUnwrap(states[.sso]?.values)
        XCTAssertTrue(sso.historyRead)
        XCTAssertEqual(sso.lastChanged, ISO8601Time.parse("2027-04-10T09:30:00.111Z"))
        XCTAssertEqual(sso.rows.first, .init(label: "SSO enabled", value: .flag(true)))
        XCTAssertEqual(sso.rows.first { $0.label == "Configuration type" }?.value, .text("OIDC"))
        XCTAssertEqual(states[.checkIn]?.fact, .notCollected)
        XCTAssertEqual(states[.reEnrollment]?.fact, .notPermitted(["Read Re-enrollment"]))
        XCTAssertEqual(states[.logRetention]?.fact, .unreadable, "never values")
    }

    func testAFailureAfterLandingAndAnOldSnapshotReadAsOf() throws {
        let dir = try dataDir()
        try Self.land(try Self.reduced(.checkIn, history: []), kind: "client-check-in", in: dir,
                      stamp: "20270401T080000")
        var state = try XCTUnwrap(ManagementSettings.load(
            dataDir: dir, maxCacheAgeHours: 48, now: now).groups.first { $0.group == .checkIn })
        XCTAssertNotNil(state.stale, "past max_cache_age_hours")
        XCTAssertEqual(state.values?.rows.first?.value, .everyMinutes(1))
        StateFileStore(directory: dir.appendingPathComponent("state")).record(
            .failed(exitCode: 1), report: "client-check-in", at: now)
        state = try XCTUnwrap(ManagementSettings.load(
            dataDir: dir, maxCacheAgeHours: nil, now: now).groups.first { $0.group == .checkIn })
        XCTAssertNotNil(state.stale, "failed since it landed")
        XCTAssertNotNil(state.values)
    }

    func testChangedRecentlyCountsThirtyCalendarDaysInclusive() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        func daysAgo(_ days: Double) -> Date { now.addingTimeInterval(-days * 86_400) }
        XCTAssertTrue(
            ManagementSettings.changedRecently(daysAgo(29), now: now, calendar: calendar))
        XCTAssertTrue(ManagementSettings.changedRecently(daysAgo(30), now: now, calendar: calendar))
        XCTAssertFalse(
            ManagementSettings.changedRecently(daysAgo(31), now: now, calendar: calendar))
        XCTAssertTrue(ManagementSettings.changedRecently(daysAgo(-2), now: now, calendar: calendar),
                      "a change dated ahead is today")
        XCTAssertFalse(ManagementSettings.changedRecently(nil, now: now, calendar: calendar))
    }

    func testHistoryNotReadAndNoHistoryAreTheirOwnWords() throws {
        let dir = try dataDir()
        try Self.land(try Self.reduced(.reEnrollment, historyError: "exit 5"),
                      kind: "re-enrollment", in: dir)
        try Self.land(try Self.reduced(.logRetention), kind: "log-flushing", in: dir)
        let groups = ManagementSettings.load(dataDir: dir, maxCacheAgeHours: nil, now: now).groups
        let byGroup = Dictionary(uniqueKeysWithValues: groups.map { ($0.group, $0) })
        XCTAssertEqual(ManagementSettings.historyText(try XCTUnwrap(byGroup[.reEnrollment])),
                       "Change history not read")
        XCTAssertEqual(ManagementSettings.historyText(try XCTUnwrap(byGroup[.logRetention])),
                       "No change history for this group")
        let logs = try XCTUnwrap(byGroup[.logRetention]?.values)
        XCTAssertEqual(logs.rows.first?.value, .atHour(1))
        XCTAssertEqual(ManagementSettings.text(logs.rows[1].value), "1 MONTH")
        XCTAssertTrue(logs.rows[1].isJamfText)
    }

    func testTheCardListsChangedGroupsThenTheUnchangedCount() throws {
        let lines = ManagementSettingsSection.lines(
            DemoData.managementSettings, mobileOnly: false, now: DemoData.referenceDate)
        XCTAssertEqual(lines.count, 5)
        XCTAssertTrue(lines[0].hasPrefix("SSO changed on "), lines[0])
        XCTAssertEqual(lines[1], "1 group unchanged in 30 days")
        XCTAssertTrue(lines.contains { $0.hasPrefix("Re-enrollment: Not permitted") }, "\(lines)")
        XCTAssertTrue(lines.contains("Log retention: no change history for this group"))
        XCTAssertTrue(lines.contains("Restricted software: 3 records"), "\(lines)")
        let mobile = ManagementSettingsSection.lines(
            DemoData.managementSettings, mobileOnly: true, now: DemoData.referenceDate)
        XCTAssertFalse(mobile.contains("1 group unchanged in 30 days"), "check-in is Mac-only")
        XCTAssertFalse(mobile.contains { $0.hasPrefix("Restricted software") }, "Mac-only")
    }

    func testAStaleGroupSaysWhenItLastChangedAndAFutureDateShowsAsToday() {
        let now = DemoData.referenceDate
        let old = ManagementSettings.Values(
            rows: [], lastChanged: now.addingTimeInterval(-90 * 86_400), historyRead: true)
        let future = ManagementSettings.Values(
            rows: [], lastChanged: now.addingTimeInterval(400 * 86_400), historyRead: true)
        let settings = ManagementSettings(groups: [
            .init(group: .checkIn, fact: .value(.settings(old), stale: now)),
            .init(group: .sso, fact: .value(.settings(future), stale: nil)),
        ])
        let lines = ManagementSettingsSection.lines(settings, mobileOnly: false, now: now)
        let today = now.formatted(date: .abbreviated, time: .omitted)
        XCTAssertEqual(lines.first, "SSO changed on \(today)")
        XCTAssertTrue(lines.contains { $0.hasPrefix("Check-in last changed on ") }, "\(lines)")
        XCTAssertNil(lines.joined().range(of: #"\d{4}-\d{2}-\d{2}"#, options: .regularExpression),
                     "no ISO date on the card")
    }

    func testOnlyCheckInAndRestrictedSoftwareAreMacOnlyAsTheCollectSays() {
        XCTAssertEqual(ManagementSettings.Group.allCases.filter { !$0.isServerWide },
                       [.checkIn, .restrictedSoftware])
    }

    // MARK: - Restricted software

    private func restricted(_ fact: ServerHealth.FactState) -> ManagementSettings {
        ManagementSettings(groups: [.init(group: .restrictedSoftware, fact: fact)])
    }

    private func counted(_ total: Int) -> ServerHealth.FactState {
        .value(.settings(.init(rows: [.init(label: "Records", value: .count(total))],
                               lastChanged: nil, historyRead: false)), stale: nil)
    }

    func testALandedCountReadsFromTheFixtureAndShowsAsRecords() throws {
        let dir = try dataDir()
        try Self.land(try Self.reduced(.restrictedSoftware), kind: "restricted-software", in: dir)
        let state = try XCTUnwrap(ManagementSettings.load(
            dataDir: dir, maxCacheAgeHours: nil, now: now).groups
            .first { $0.group == .restrictedSoftware })
        XCTAssertEqual(state.recordCount, 2)
        XCTAssertEqual(state.values?.rows, [.init(label: "Records", value: .count(2))])
        XCTAssertFalse(state.group.hasHistory)
        XCTAssertEqual(ManagementSettings.historyText(state), "No change history for this group")
    }

    func testAZeroCountIsAMeasuredZeroNeverADash() {
        XCTAssertEqual(ManagementSettings.text(.count(0)), "0 records")
        let lines = ManagementSettingsSection.lines(
            restricted(counted(0)), mobileOnly: false, now: now)
        XCTAssertEqual(lines, ["Restricted software: 0 records"])
    }

    func testTheCardLineUsesTheOneAndTheManyForms() {
        XCTAssertEqual(ManagementSettings.text(.count(1)), "1 record")
        XCTAssertEqual(ManagementSettings.text(.count(2)), "2 records")
        XCTAssertEqual(ManagementSettingsSection.lines(
            restricted(counted(1)), mobileOnly: false, now: now), ["Restricted software: 1 record"])
        XCTAssertEqual(ManagementSettingsSection.lines(
            restricted(counted(2)), mobileOnly: false, now: now),
                       ["Restricted software: 2 records"])
    }

    func testASnapshotWithoutAWholeTotalIsUnreadableNeverZero() throws {
        for raw: [String: Any] in [[:], ["total": "2"], ["total": 2.5], ["total": true]] {
            XCTAssertNil(ManagementSettings.decode(raw, group: .restrictedSoftware), "\(raw)")
        }
        let dir = try dataDir()
        try Self.land(Data(#"{"other":1}"#.utf8), kind: "restricted-software", in: dir)
        let state = ManagementSettings.load(dataDir: dir, maxCacheAgeHours: nil, now: now).groups
            .first { $0.group == .restrictedSoftware }
        XCTAssertEqual(state?.fact, .unreadable)
        XCTAssertEqual(ServerHealth.text(for: .unreadable), "Could not be read")
    }

    func testARefusalOnTheCardNamesThePrivilege() {
        let lines = ManagementSettingsSection.lines(
            restricted(.notPermitted(["Read Restricted Software"])), mobileOnly: false, now: now)
        XCTAssertEqual(lines, ["Restricted software: Not permitted: Read Restricted Software"])
    }

    /// A Classic row lists no privilege, so jamf-cli's refusal may name none; the card and
    /// Config Doctor still say which one the login needs.
    func testARefusalThatNamesNoPrivilegeStillNamesTheSupplementedOne() throws {
        let dir = try dataDir()
        let store = StateFileStore(directory: dir.appendingPathComponent("state"))
        store.record(
            .failed(exitCode: 5), report: ReportEngine.restrictedSoftwareKind, at: now,
            cause: FailureCause(kind: .missingPermission, names: [], hint: nil, exitCode: 5))
        let state = ManagementSettings.load(dataDir: dir, maxCacheAgeHours: nil, now: now).groups
            .first { $0.group == .restrictedSoftware }
        XCTAssertEqual(state?.fact, .notPermitted(["Read Restricted Software"]))
        XCTAssertEqual(
            CommandCatalog.supplementalNames(forKind: ReportEngine.restrictedSoftwareKind),
            ["Read Restricted Software"])
        XCTAssertEqual(CommandCatalog.supplementalNames(forKind: "no-such-kind"), [])
        // The closure Doctor passes: with no catalog read it is the supplement, never empty.
        XCTAssertEqual(
            ConfigDoctorService.privilegeNames(
                forKind: ReportEngine.restrictedSoftwareKind, catalog: nil),
            ["Read Restricted Software"])
        let bare = FailureCause(kind: .missingPermission, names: [], hint: nil, exitCode: 5)
        let row = ConfigDoctorService.serverHealthRows(
            refused: [ReportEngine.restrictedSoftwareKind: bare],
            catalogPrivileges: CommandCatalog.supplementalNames(forKind:)).first
        XCTAssertEqual(row?.detail, "Restricted software needs Read Restricted Software")
    }

    func testTheCountLeavesAMobileOnlyFleetAndNeverFeedsTheUnchangedCount() {
        let settings = restricted(counted(2))
        XCTAssertTrue(settings.shown(mobileOnly: true).isEmpty)
        XCTAssertEqual(settings.shown(mobileOnly: false).count, 1)
        XCTAssertFalse(ManagementSettingsSection.lines(settings, mobileOnly: false, now: now)
            .contains { $0.contains("unchanged") })
    }

    func testDemoDataIsWithinItsReferenceDate() {
        let sso = DemoData.managementSettings.groups.first { $0.group == .sso }?.values
        let changed = try? XCTUnwrap(sso?.lastChanged)
        XCTAssertNotNil(changed)
        XCTAssertLessThanOrEqual(changed ?? .distantFuture, DemoData.referenceDate)
        XCTAssertTrue(ManagementSettings.changedRecently(changed, now: DemoData.referenceDate))
    }
}
