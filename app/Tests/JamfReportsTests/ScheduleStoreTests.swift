import XCTest
@testable import JamfReports

final class ScheduleStoreTests: XCTestCase {

    private func tempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("schedule-store-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    private func sample(name: String = "nightly", profile: String = "alpha") -> Schedule {
        Schedule(
            name: name, profile: profile, schedule: "Daily 06:20", cadence: "daily",
            mode: .jamfCLIFull, next: "—", last: "—", lastStatus: .ok, artifacts: [],
            enabled: true, tiers: [.refresh, .scan]
        )
    }

    func testAppSupportDirectoryIsCreatedPrivate() throws {
        let home = try tempDir()
        let dir = AppSupport.directory(home: home)
        XCTAssertEqual(dir.path, home.appendingPathComponent(
            "Library/Application Support/JamfReports").path)
        let attrs = try FileManager.default.attributesOfItem(atPath: dir.path)
        XCTAssertEqual((attrs[.posixPermissions] as? NSNumber)?.int16Value, 0o700)
    }

    /// The store, the tick stamps and the lock all live in this directory, so a
    /// test that used the real one would edit the developer's own schedules.
    func testTestRootRedirectsTheAppSupportDirectory() throws {
        let root = try tempDir()
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
        addTeardownBlock { unsetenv("JRC_TEST_WORKSPACES_ROOT") }
        let dir = AppSupport.directory()
        XCTAssertEqual(dir.path, root.appendingPathComponent(".app-support").path)
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.path))
    }

    /// A test that sets no root still never reaches the developer's store or the background
    /// item's lock: under XCTest the real home resolves to this process's temporary directory.
    func testATestWithoutARootStaysOutOfTheRealDirectory() {
        let saved = ProcessInfo.processInfo.environment["JRC_TEST_WORKSPACES_ROOT"]
        unsetenv("JRC_TEST_WORKSPACES_ROOT")
        defer { if let saved { setenv("JRC_TEST_WORKSPACES_ROOT", saved, 1) } }
        let home = FileManager.default.homeDirectoryForCurrentUser
        let dir = AppSupport.resolved(home: home)
        XCTAssertFalse(dir.path.hasPrefix(home.appendingPathComponent("Library").path),
                       "resolved to \(dir.path)")
        XCTAssertTrue(dir.path.hasPrefix(FileManager.default.temporaryDirectory.path))
        XCTAssertEqual(AppSupport.resolved(home: home), dir, "one directory per test process")
    }

    /// The reader refuses a file past `readLimit`, so a write past it would leave a list the
    /// app then calls unreadable and every hand-built schedule would stop. The writer refuses
    /// first and leaves the file as it was.
    func testASaveThatWouldNotReadBackIsRefusedAndKeepsTheFile() throws {
        let store = ScheduleStore(url: try tempDir().appendingPathComponent("schedules.json"))
        let small = try XCTUnwrap(ScheduleRecord(schedule: sample()))
        try store.save([small])
        let before = try Data(contentsOf: store.url)
        let huge = try XCTUnwrap(ScheduleRecord(
            schedule: sample(name: String(repeating: "x", count: ScheduleStore.readLimit))))
        XCTAssertThrowsError(try store.save([small, huge])) {
            XCTAssertEqual($0 as? ScheduleStore.WriteFailure, .tooLarge)
            XCTAssertEqual(
                $0.englishDescription,
                "The schedule list is larger than the app reads, so it was not saved. "
                    + "Remove schedules you do not use.")
        }
        XCTAssertEqual(try Data(contentsOf: store.url), before)
        XCTAssertEqual(try store.read(), [small])
    }

    func testRecordRoundTripsThroughSchedule() throws {
        let record = try XCTUnwrap(ScheduleRecord(schedule: sample()))
        XCTAssertEqual(record.label, "com.github.tonyyo11.jamf-reports-community.alpha.nightly")
        let back = record.toSchedule()
        XCTAssertEqual(back.name, "nightly")
        XCTAssertEqual(back.profile, "alpha")
        XCTAssertEqual(back.mode, .jamfCLIFull)
        XCTAssertEqual(back.tiers, [.refresh, .scan])
        XCTAssertEqual(back.schedule, "Daily 06:20")
        XCTAssertEqual(back.launchAgentLabel, record.label)
        XCTAssertFalse(back.isMulti)
    }

    func testMultiRecordKeepsExclusions() throws {
        var s = sample(name: "fleet")
        s.multiTarget = MultiTarget(scope: .all)
        s.excludedProfiles = ["dummy"]
        let record = try XCTUnwrap(ScheduleRecord(schedule: s))
        XCTAssertTrue(record.allWorkspaces)
        XCTAssertEqual(record.label, "com.github.tonyyo11.jamf-reports-community.multi.fleet")
        let back = record.toSchedule()
        XCTAssertTrue(back.isMulti)
        XCTAssertEqual(back.excludedProfiles, ["dummy"])
        XCTAssertEqual(back.profile, "")
    }

    func testRecordRefusesManagedLabelAndInvalidName() {
        var managed = sample(name: "managed-freshness")
        managed.multiTarget = MultiTarget(scope: .all)
        XCTAssertNil(ScheduleRecord(schedule: managed))
        XCTAssertNil(ScheduleRecord(schedule: sample(name: "")))
    }

    /// Only a missing file is an empty store. A file that is there and cannot be read or
    /// decoded is a failure, and reading it never moves it.
    func testReadIsEmptyOnlyForAMissingFile() throws {
        let dir = try tempDir()
        let url = dir.appendingPathComponent("schedules.json")
        XCTAssertEqual(try ScheduleStore(url: url).read(), [])

        try Data("not json".utf8).write(to: url)
        XCTAssertThrowsError(try ScheduleStore(url: url).read()) {
            XCTAssertEqual(($0 as? ScheduleStore.ReadFailure)?.cause, .undecodable)
        }
        XCTAssertEqual(try Data(contentsOf: url), Data("not json".utf8), "left where it was")
        XCTAssertEqual(ScheduleStore(url: url).loadOrEmpty(), [], "a screen shows none")
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))

        try FileManager.default.removeItem(at: url)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        XCTAssertThrowsError(try ScheduleStore(url: url).read()) {
            XCTAssertEqual(($0 as? ScheduleStore.ReadFailure)?.cause, .unreadable)
        }

        try FileManager.default.removeItem(at: url)
        try Data(repeating: 0x20, count: ScheduleStore.readLimit + 1).write(to: url)
        XCTAssertThrowsError(try ScheduleStore(url: url).read()) {
            XCTAssertEqual(($0 as? ScheduleStore.ReadFailure)?.cause, .unreadable)
        }
    }

    /// A writer cannot start from what it could not read: the save would replace the file with
    /// just the new record (an atomic write replaces a file whatever its permissions are).
    /// The overdue digest leaves hand-built schedules out while the list cannot be read, and the
    /// log says so; a missing or readable list is nothing to warn about.
    func testTheDigestWarnsOnlyForAListThatCannotBeRead() throws {
        let url = try tempDir().appendingPathComponent("schedules.json")
        XCTAssertNil(overdueDigestListWarning(store: ScheduleStore(url: url)), "no file")
        _ = try ScheduleStore(url: url).upsert(try XCTUnwrap(ScheduleRecord(schedule: sample())))
        XCTAssertNil(overdueDigestListWarning(store: ScheduleStore(url: url)), "reads")
        try Data("not json".utf8).write(to: url)
        let warning = try XCTUnwrap(overdueDigestListWarning(store: ScheduleStore(url: url)))
        XCTAssertTrue(warning.hasPrefix("[warn] schedules.json cannot be read"), warning)
        XCTAssertFalse(warning.contains(url.path), "no path")
    }

    func testWritersRefuseAFileThatCannotBeReadAndLeaveItAsItWas() throws {
        let url = try tempDir().appendingPathComponent("schedules.json")
        let store = ScheduleStore(url: url)
        let record = try XCTUnwrap(ScheduleRecord(schedule: sample()))
        _ = try store.upsert(record)
        let before = try Data(contentsOf: url)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: url.path)
        addTeardownBlock {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o600], ofItemAtPath: url.path)
        }

        // The Schedules screen's save-failed alert shows `localizedDescription`.
        XCTAssertThrowsError(try store.upsert(record)) {
            XCTAssertEqual(($0 as? ScheduleStore.ReadFailure)?.cause, .unreadable)
            XCTAssertEqual(
                $0.localizedDescription,
                "schedules.json could not be opened, so it was not read. "
                    + "Restore a copy of the file.")
            XCTAssertFalse($0.localizedDescription.contains(url.path), "no path")
        }
        XCTAssertThrowsError(try store.remove(label: record.label))
        XCTAssertThrowsError(try store.retarget(from: "alpha", to: "beta", keepTargetIn: []))

        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        XCTAssertEqual(try Data(contentsOf: url), before)
    }

    /// A corrupt file is the operator's only copy: a writer moves it aside before the save
    /// can replace it, and starts from empty. A merge's retarget leaves it alone and throws.
    func testCorruptStoreIsMovedAsideBeforeTheNextSaveCanOverwriteIt() throws {
        let dir = try tempDir()
        let url = dir.appendingPathComponent("schedules.json")
        try Data("not json".utf8).write(to: url)
        XCTAssertThrowsError(try ScheduleStore(url: url).retarget(
            from: "alpha", to: "beta", keepTargetIn: []))
        XCTAssertEqual(try Data(contentsOf: url), Data("not json".utf8), "retarget left it")

        let moved = try ScheduleStore(url: url).upsert(
            try XCTUnwrap(ScheduleRecord(schedule: sample())))

        XCTAssertEqual(try ScheduleStore(url: url).read().count, 1)
        let aside = try FileManager.default.contentsOfDirectory(atPath: dir.path)
            .filter { $0.hasPrefix("schedules.json.broken-") }
        XCTAssertEqual(aside.count, 1)
        XCTAssertEqual(moved?.lastPathComponent, aside.first, "the write names the file it moved")
        let notice = ScheduleStore.setAsideNotice(try XCTUnwrap(moved))
        XCTAssertTrue(notice.contains(try XCTUnwrap(aside.first)), notice)
        XCTAssertFalse(notice.contains(dir.path), "the notice carries no folder")
        let kept = try Data(contentsOf: dir.appendingPathComponent(try XCTUnwrap(aside.first)))
        XCTAssertEqual(kept, Data("not json".utf8))
    }

    /// A write to a file that reads sets nothing aside, so there is nothing to tell the user.
    func testAWriteToAReadableStoreSetsNothingAside() throws {
        let url = try tempDir().appendingPathComponent("schedules.json")
        let store = ScheduleStore(url: url)
        let record = try XCTUnwrap(ScheduleRecord(schedule: sample()))
        XCTAssertNil(try store.upsert(record), "a new file")
        XCTAssertNil(try store.upsert(record), "a readable one")
        XCTAssertNil(try store.remove(label: record.label))
    }

    func testRemoveOnACorruptStoreNamesTheFileItMoved() throws {
        let dir = try tempDir()
        let url = dir.appendingPathComponent("schedules.json")
        try Data("not json".utf8).write(to: url)
        let moved = try XCTUnwrap(ScheduleStore(url: url).remove(label: "none"))
        XCTAssertTrue(moved.lastPathComponent.hasPrefix("schedules.json.broken-"))
        XCTAssertEqual(try Data(contentsOf: moved), Data("not json".utf8), "kept as it was")
        XCTAssertEqual(try ScheduleStore(url: url).read(), [])
    }

    /// The caller of a write sees only its throw: when the save fails after the file was moved,
    /// the error says where the old list is.
    func testASaveThatFailsAfterASetAsideNamesTheFileItMoved() throws {
        let dir = try tempDir()
        let url = dir.appendingPathComponent("schedules.json")
        try Data("not json".utf8).write(to: url)
        let huge = try XCTUnwrap(ScheduleRecord(
            schedule: sample(name: String(repeating: "x", count: ScheduleStore.readLimit))))

        XCTAssertThrowsError(try ScheduleStore(url: url).upsert(huge)) { error in
            let failure = error as? ScheduleStore.SaveFailedAfterSetAside
            XCTAssertEqual(failure?.underlying as? ScheduleStore.WriteFailure, .tooLarge)
            let kept = failure?.setAside.lastPathComponent ?? ""
            XCTAssertTrue(kept.hasPrefix("schedules.json.broken-"), kept)
            XCTAssertEqual(
                error.englishDescription,
                "The schedule list is larger than the app reads, so it was not saved. "
                    + "Remove schedules you do not use. "
                    + "The old schedule list was not valid data; it is kept as \(kept).")
            XCTAssertFalse(error.englishDescription.contains(dir.path), "no folder")
        }
        let aside = try FileManager.default.contentsOfDirectory(atPath: dir.path)
            .filter { $0.hasPrefix("schedules.json.broken-") }
        XCTAssertEqual(aside.count, 1)
        XCTAssertEqual(
            try Data(contentsOf: dir.appendingPathComponent(try XCTUnwrap(aside.first))),
            Data("not json".utf8))
    }

    /// A refused save with nothing set aside throws the plain failure, not the wrapper.
    func testASaveThatFailsOnAReadableStoreThrowsThePlainFailure() throws {
        let store = ScheduleStore(url: try tempDir().appendingPathComponent("schedules.json"))
        let huge = try XCTUnwrap(ScheduleRecord(
            schedule: sample(name: String(repeating: "x", count: ScheduleStore.readLimit))))
        XCTAssertThrowsError(try store.upsert(huge)) {
            XCTAssertEqual($0 as? ScheduleStore.WriteFailure, .tooLarge)
        }
    }

    func testUpsertReplacesByLabelAndRemoveDeletes() throws {
        let url = try tempDir().appendingPathComponent("schedules.json")
        let store = ScheduleStore(url: url)
        var a = try XCTUnwrap(ScheduleRecord(schedule: sample()))
        _ = try store.upsert(a)
        a.enabled = false
        _ = try store.upsert(a)
        XCTAssertEqual(try store.read().count, 1)
        XCTAssertEqual(try store.read().first?.enabled, false)
        _ = try store.remove(label: a.label)
        XCTAssertEqual(try store.read(), [])
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        XCTAssertEqual((attrs[.posixPermissions] as? NSNumber)?.int16Value, 0o600)
    }

    /// A stored `csv-assisted` schedule keeps collecting as jamf-cli-full, and says so on its run.
    func testARetiredCSVAssistedRecordRunsAsJamfCLIFull() throws {
        let json = """
        [{"label":"com.github.tonyyo11.jamf-reports-community.alpha.weekly","name":"weekly",
          "profile":"alpha","mode":"csv-assisted","schedule":"Mon 07:00"},
         {"label":"com.github.tonyyo11.jamf-reports-community.alpha.daily","name":"daily",
          "profile":"alpha","mode":"jamf-cli-full","schedule":"Mon 07:00"}]
        """
        let url = try tempDir().appendingPathComponent("schedules.json")
        try Data(json.utf8).write(to: url)
        let schedules = try ScheduleStore(url: url).read().map { $0.toSchedule() }
        XCTAssertEqual(schedules.map(\.mode), [.jamfCLIFull, .jamfCLIFull])
        XCTAssertEqual(schedules.map(\.retiredCSVAssisted), [true, false])
        XCTAssertNil(Schedule.RunMode(rawValue: "csv-assisted"))
        XCTAssertEqual(Schedule.RunMode(stored: "csv-assisted"), .jamfCLIFull)
        XCTAssertEqual(Schedule.RunMode(stored: "backup"), .backup)
        XCTAssertNil(Schedule.RunMode(stored: "nope"))
    }

    func testDecodeIsLenientToUnknownAndMissingKeys() throws {
        let json = """
        [{"label":"com.github.tonyyo11.jamf-reports-community.alpha.x","name":"x",
          "profile":"alpha","mode":"backup","schedule":"Mon 07:00","futureKey":1}]
        """
        let url = try tempDir().appendingPathComponent("schedules.json")
        try Data(json.utf8).write(to: url)
        let records = try ScheduleStore(url: url).read()
        XCTAssertEqual(records.count, 1)
        XCTAssertEqual(records.first?.enabled, true)
        XCTAssertEqual(records.first?.allWorkspaces, false)
        XCTAssertNil(records.first?.tiers)
    }
}
