import XCTest
@testable import JamfReports

final class ScheduleImportTests: XCTestCase {

    private let prefix = LaunchAgentWriter.labelPrefix

    private func schedule(
        _ label: String, profile: String, multi: Bool = false, scope: MultiTarget.Scope = .all
    ) -> Schedule {
        Schedule(
            name: label.components(separatedBy: ".").last ?? label, profile: profile,
            schedule: "Daily 06:20", cadence: "custom", mode: .jamfCLIFull, next: "—",
            last: "—", lastStatus: .ok, artifacts: [], enabled: true, launchAgentLabel: label,
            multiTarget: multi ? MultiTarget(scope: scope) : nil)
    }

    func testPlanImportsHandBuiltSkipsManagedReportsUnparseable() {
        let managed = schedule("\(prefix).multi.managed-scan", profile: "", multi: true)
        let user = schedule("\(prefix).alpha.nightly", profile: "alpha")
        let userMulti = schedule("\(prefix).multi.fleet", profile: "", multi: true)
        let result = ScheduleImport.plan(
            installed: [managed, user, userMulti], unparseable: ["broken.plist"])
        XCTAssertEqual(result.imported.map(\.label), [
            "\(prefix).alpha.nightly", "\(prefix).multi.fleet"])
        XCTAssertEqual(result.managedLabels, ["\(prefix).multi.managed-scan"])
        XCTAssertEqual(result.unparseable, ["broken.plist"])
        XCTAssertEqual(result.imported.first?.workspace, "alpha")
        XCTAssertEqual(result.imported.last?.allWorkspaces, true)
    }

    /// The store holds only "all profiles", so importing a list-scoped plist would run it
    /// against every profile.
    func testPlanRefusesAListScopedLegacyMulti() {
        let listed = schedule(
            "\(prefix).multi.some", profile: "", multi: true, scope: .list(["alpha", "beta"]))
        let result = ScheduleImport.plan(installed: [listed], unparseable: [])
        XCTAssertTrue(result.imported.isEmpty)
        XCTAssertEqual(result.refused.map(\.label), ["\(prefix).multi.some"])
        XCTAssertTrue(result.refused.first?.reason.contains("list of profiles") == true)
    }

    func testPlanRefusesAFilterScopedLegacyMulti() {
        let filtered = schedule(
            "\(prefix).multi.prod", profile: "", multi: true, scope: .filter("prod*"))
        let all = schedule("\(prefix).multi.fleet", profile: "", multi: true)
        let result = ScheduleImport.plan(installed: [filtered, all], unparseable: [])
        XCTAssertEqual(result.imported.map(\.label), ["\(prefix).multi.fleet"])
        XCTAssertEqual(result.refused.map(\.label), ["\(prefix).multi.prod"])
        XCTAssertTrue(result.refused.first?.reason.contains("filter") == true)
    }

    func testRunIfNeededLeavesARefusedScheduleOutOfTheStore() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let store = ScheduleStore(url: dir.appendingPathComponent("schedules.json"))
        let defaults = InMemoryDefaults(suiteName: "ScheduleImportTests-\(UUID().uuidString)")!
        let listed = schedule(
            "\(prefix).multi.some", profile: "", multi: true, scope: .list(["alpha"]))
        let result = ScheduleImport.runIfNeeded(
            store: store, defaults: defaults, installed: { ([listed], []) })
        XCTAssertEqual(result?.refused.count, 1)
        XCTAssertTrue(try store.read().isEmpty)
    }

    func testRunIfNeededImportsOnceAndSetsTheFlag() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let store = ScheduleStore(url: dir.appendingPathComponent("schedules.json"))
        let defaults = InMemoryDefaults(suiteName: "ScheduleImportTests-\(UUID().uuidString)")!
        let user = schedule("\(prefix).alpha.nightly", profile: "alpha")

        let first = ScheduleImport.runIfNeeded(
            store: store, defaults: defaults, installed: { ([user], []) })
        XCTAssertEqual(first?.imported.count, 1)
        XCTAssertEqual(first?.written, 1)
        XCTAssertEqual(try store.read().map(\.label), ["\(prefix).alpha.nightly"])

        let second = ScheduleImport.runIfNeeded(
            store: store, defaults: defaults, installed: { ([user], []) })
        XCTAssertNil(second, "a second launch must not re-import")
    }

    /// A store that cannot be read is not an empty one: the import writes nothing over it and
    /// leaves the flag unset, so the next launch tries again.
    func testRunIfNeededLeavesAnUnreadableStoreAloneAndTriesAgain() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let store = ScheduleStore(url: dir.appendingPathComponent("schedules.json"))
        try store.save([try XCTUnwrap(ScheduleRecord(
            schedule: schedule("\(prefix).alpha.keep", profile: "alpha")))])
        let before = try Data(contentsOf: store.url)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: store.url.path)
        addTeardownBlock {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o600], ofItemAtPath: store.url.path)
        }
        let defaults = InMemoryDefaults(suiteName: "ScheduleImportTests-\(UUID().uuidString)")!

        let result = ScheduleImport.runIfNeeded(
            store: store, defaults: defaults,
            installed: { ([self.schedule("\(self.prefix).alpha.nightly", profile: "alpha")], []) })

        XCTAssertEqual(result?.written, 0)
        XCTAssertFalse(defaults.bool(forKey: ScheduleImport.defaultsKey), "tries again")
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o600], ofItemAtPath: store.url.path)
        XCTAssertEqual(try Data(contentsOf: store.url), before)
    }

    /// With nothing to import the store is not read at all: a store that cannot be read (here
    /// a folder at its name) would otherwise count as a failed import and the next launch would
    /// try again for nothing, and a store that is not valid data is left as it is.
    func testRunIfNeededDoesNotReadTheStoreWhenThereIsNothingToImport() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("schedules.json")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        let defaults = InMemoryDefaults(suiteName: "ScheduleImportTests-\(UUID().uuidString)")!

        _ = ScheduleImport.runIfNeeded(
            store: ScheduleStore(url: url), defaults: defaults, installed: { ([], []) })
        XCTAssertTrue(defaults.bool(forKey: ScheduleImport.defaultsKey), "nothing left to retry")

        try FileManager.default.removeItem(at: url)
        try Data("not json".utf8).write(to: url)
        _ = ScheduleImport.runIfNeeded(
            store: ScheduleStore(url: url), defaults: InMemoryDefaults(
                suiteName: "ScheduleImportTests-\(UUID().uuidString)")!,
            installed: { ([], []) })
        XCTAssertEqual(try Data(contentsOf: url), Data("not json".utf8), "not copied or replaced")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path).count, 1)
    }

    func testRunIfNeededNeverOverwritesAnExistingRecord() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let store = ScheduleStore(url: dir.appendingPathComponent("schedules.json"))
        var existing = try XCTUnwrap(ScheduleRecord(
            schedule: schedule("\(prefix).alpha.nightly", profile: "alpha")))
        existing.enabled = false
        try store.save([existing])
        let defaults = InMemoryDefaults(suiteName: "ScheduleImportTests-\(UUID().uuidString)")!
        _ = ScheduleImport.runIfNeeded(
            store: store, defaults: defaults,
            installed: { ([self.schedule("\(self.prefix).alpha.nightly", profile: "alpha")], []) })
        XCTAssertEqual(try store.read().first?.enabled, false)
    }

    @MainActor
    func testLoadSchedulesDerivesManagedFromPolicyAndReadsStore() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let store = ScheduleStore(url: dir.appendingPathComponent("schedules.json"))
        try store.save([try XCTUnwrap(ScheduleRecord(
            schedule: schedule("\(prefix).alpha.nightly", profile: "alpha")))])
        var policy = AutomationPolicy(); policy.isManaged = true
        policy.backupsEnabled = true
        let all = WorkspaceStore.loadSchedules(policy: policy, store: store, baseProfile: "alpha")
        XCTAssertEqual(all.filter { ManagedAutomation.owns($0.launchAgentLabel ?? "") }.count, 4)
        XCTAssertEqual(all.last?.launchAgentLabel, "\(prefix).alpha.nightly")
        policy.isManaged = false
        XCTAssertEqual(WorkspaceStore.loadSchedules(
            policy: policy, store: store, baseProfile: "alpha").count, 1)
    }

    func testWantsTickerWhenManagedOrAnyHandBuiltSchedule() {
        var managed = AutomationPolicy(); managed.isManaged = true
        XCTAssertTrue(WorkspaceStore.wantsTicker(policy: managed, hasHandBuilt: false))
        XCTAssertTrue(WorkspaceStore.wantsTicker(policy: AutomationPolicy(), hasHandBuilt: true))
        XCTAssertFalse(WorkspaceStore.wantsTicker(policy: AutomationPolicy(), hasHandBuilt: false))
    }
}
