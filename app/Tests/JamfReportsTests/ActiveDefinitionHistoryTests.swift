import XCTest
@testable import JamfReports

/// The Active series across the change of definition: one marker where `total - stale` becomes
/// the Macs in contact, the note that names it, the once-only walk, and the cached ages a
/// development build wrote without the split.
final class ActiveDefinitionHistoryTests: XCTestCase {
    private let thirty = StaleRule(days: 30)

    /// A day counted under `rule` from `ages` (4 stale and 3 active at 30 days), or a day from
    /// before 2.13 with the count alone when `ages` is nil.
    private func day(
        _ date: String, ages: StaleAgeCounts?, rule: StaleRule? = nil,
        scope: RecordedFleetScope? = nil
    ) -> DailySummary {
        let counted = rule ?? thirty
        return DailySummary(
            date: date, totalDevices: 10, fileVaultPct: nil, compliancePct: nil,
            staleCount: ages.flatMap { $0.count(atDays: counted.days) } ?? 4,
            osCurrentPct: nil, crowdstrikePct: nil, patchPct: nil, source: "jamf-cli",
            staleRule: ages == nil ? nil : RecordedStaleRule(counted), staleAges: ages,
            fleetScope: scope)
    }

    private func marked(_ days: [DailySummary]) -> [String] {
        TrendStore.definitionChangeDates(of: .activeDevices, in: days).map {
            SummaryJSONParser.dateFormatter.string(from: $0)
        }
    }

    func testTheChangeToTheMacsInContactIsOneMarkerWithItsNote() throws {
        let days = [day("2026-12-01", ages: nil), day("2026-12-02", ages: nil),
                    day("2026-12-03", ages: .tenMacs), day("2026-12-04", ages: .tenMacs)]
        XCTAssertEqual(marked(days), ["2026-12-03"])
        let reason = try XCTUnwrap(TrendStore.definitionChangeReason(of: .activeDevices, in: days))
        XCTAssertTrue(reason.contains("Active now counts the Macs with a date within 30 days"), reason)
        XCTAssertTrue(TrendStore.definitionChangeDates(of: .stale, in: days).isEmpty,
                      "the stale line does not break: its figures are unchanged")
    }

    func testADayBeforeTheRuleWasRecordedReadsTheOldDefinitionWhateverRuleItInherits() {
        let days = [day("2026-12-01", ages: nil), day("2026-12-02", ages: .tenMacs)]
        XCTAssertEqual(days[0].activeDefinition, .notStale)
        XCTAssertEqual(days[0].activeDeviceCount, 6)
        XCTAssertTrue(days[0].activeCountIsOlder)
        XCTAssertFalse(days[1].activeCountIsOlder)
        XCTAssertEqual(marked(days), ["2026-12-02"])
    }

    func testTheDefinitionNoteIsShownWhenTheRuleChangesOnTheSameDay() throws {
        let forty = StaleRule(days: 45)
        let days = [day("2026-12-01", ages: StaleAgeCounts.tenMacs.withoutActivity),
                    day("2026-12-02", ages: .tenMacs, rule: forty)]
        let reason = try XCTUnwrap(TrendStore.definitionChangeReason(of: .activeDevices, in: days))
        XCTAssertTrue(reason.contains("Active now counts"), reason)
        XCTAssertTrue(reason.contains("45 days"), reason)
        XCTAssertFalse(reason.contains("A Mac is now stale"), reason)
    }

    func testTheScopeNoteComesBeforeTheDefinitionNote() throws {
        let scoped = RecordedFleetScope(
            macsKey: RecordedFleetScope.unmanagedOut, mobileKey: RecordedFleetScope.unmanagedOut,
            macsBase: "security", macsLeftOut: 4, mobileLeftOut: 2, macsUnknown: 1)
        let days = [day("2026-12-01", ages: nil), day("2026-12-02", ages: .tenMacs, scope: scoped)]
        let reason = try XCTUnwrap(TrendStore.definitionChangeReason(of: .activeDevices, in: days))
        XCTAssertFalse(reason.contains("Active now counts"), reason)
        XCTAssertTrue(reason.contains("left out"), reason)
    }

    func testTheDefinitionNoteReadsOneDayAtAOneDayThreshold() throws {
        let one = StaleRule(days: 1)
        let days = [day("2026-12-01", ages: nil, rule: one), day("2026-12-02", ages: .tenMacs, rule: one)]
        let reason = try XCTUnwrap(TrendStore.definitionChangeReason(of: .activeDevices, in: days))
        XCTAssertTrue(reason.contains("within 1 day."), reason)
    }

    /// The loader runs the walk and a recount on the days it is given.
    func testTheLoaderEndsTheDatedRunOnceAndRecountsTheActiveFigure() {
        let days = [day("2026-12-01", ages: .tenMacs), day("2026-12-02", ages: StaleAgeCounts.tenMacs.withoutActivity),
                    day("2026-12-03", ages: .tenMacs)]
        let loaded = TrendStore.resolvingStale(days, rule: thirty, dataDir: nil)
        XCTAssertEqual(loaded.map(\.activeDefinition), [.notStale, .notStale, .dated])
        let wider = TrendStore.resolvingStale(
            [day("2026-12-03", ages: .tenMacs)], rule: StaleRule(days: 45), dataDir: nil)
        XCTAssertEqual(wider.first?.activeDefinition, .dated)
        XCTAssertEqual(wider.first?.activeDeviceCount, StaleAgeCounts.tenMacs.active(atDays: 45))
    }

    func testTheWalkChangesTheDefinitionOnceAndMovesNoStaleFigure() {
        let days = [day("2026-12-01", ages: .tenMacs), day("2026-12-02", ages: StaleAgeCounts.tenMacs.withoutActivity),
                    day("2026-12-03", ages: .tenMacs)]
        XCTAssertEqual(marked(days), ["2026-12-02", "2026-12-03"], "unwalked: two changes")
        let walked = TrendStore.endingTheDatedRun(days)
        XCTAssertEqual(walked.map(\.activeDefinition), [.notStale, .notStale, .dated])
        XCTAssertEqual(walked.map(\.activeDeviceCount), [6, 6, 3])
        XCTAssertEqual(marked(walked), ["2026-12-03"])
        for (before, after) in zip(days, walked) {
            XCTAssertEqual(after.staleCount, before.staleCount)
            XCTAssertEqual(after.staleAges?.total, before.staleAges?.total)
            for threshold in [0, 30, 45, 1000] {
                XCTAssertEqual(after.staleAges?.count(atDays: threshold),
                               before.staleAges?.count(atDays: threshold))
            }
        }
    }

    func testTheWalkCoversAScopedDayAndSkipsADayWithNoStaleCount() {
        let scoped = RecordedFleetScope(macsKey: RecordedFleetScope.unmanagedOut, mobileKey: nil)
        let mobileOnly = DailySummary(
            date: "2026-12-02", totalDevices: 3, fileVaultPct: nil, compliancePct: nil,
            staleCount: nil, osCurrentPct: nil, crowdstrikePct: nil, patchPct: nil,
            source: "jamf-cli")
        let days = [day("2026-12-01", ages: .tenMacs, scope: scoped), mobileOnly,
                    day("2026-12-03", ages: .tenMacs)]
        XCTAssertEqual(TrendStore.endingTheDatedRun(days).map(\.activeDefinition),
                       [.dated, .notStale, .dated],
                       "a day with no stale count has no Active to disagree")
        let withLegacy = days + [day("2026-12-04", ages: nil)]
        XCTAssertEqual(TrendStore.endingTheDatedRun(withLegacy).map(\.activeDefinition),
                       [.notStale, .notStale, .notStale, .notStale])
    }

    /// The loader off the profile ends the dated run even where it cannot recount: a profile
    /// name `ProfileService.isValid` refuses (edge whitespace), so there is no workspace folder.
    func testTheProfileLoaderEndsTheDatedRunWhenItCannotRecount() {
        let days = [day("2026-12-01", ages: .tenMacs), day("2026-12-02", ages: StaleAgeCounts.tenMacs.withoutActivity),
                    day("2026-12-03", ages: .tenMacs)]
        let loaded = TrendStore.resolvingStale(days, profile: " not-a-profile")
        XCTAssertEqual(loaded.map(\.activeDefinition), [.notStale, .notStale, .dated])
        XCTAssertEqual(loaded.map(\.staleCount), days.map(\.staleCount))
    }

    /// A config.yaml that does not load leaves every day's stale count as recorded, and the
    /// Active walk still ends the dated run: it needs no rule.
    func testAConfigThatDoesNotLoadStillEndsTheDatedRun() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("JRC-ActiveConfig-\(UUID().uuidString)", isDirectory: true)
        roots.append(root)
        let workspaces = root.appendingPathComponent("Jamf-Reports", isDirectory: true)
        let workspace = workspaces.appendingPathComponent("activeconfigprof", isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", workspaces.path, 1)
        defer { unsetenv("JRC_TEST_WORKSPACES_ROOT") }
        let file = workspace.appendingPathComponent("config.yaml")
        try "thresholds: [not, a, mapping\n".write(to: file, atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try ConfigLoader.loadIfPresent(from: file),
                             "the fixture must not load, or this proves nothing")
        let days = [day("2026-12-01", ages: .tenMacs),
                    day("2026-12-02", ages: StaleAgeCounts.tenMacs.withoutActivity),
                    day("2026-12-03", ages: .tenMacs)]
        let loaded = TrendStore.resolvingStale(days, profile: "activeconfigprof")
        XCTAssertEqual(loaded.map(\.activeDefinition), [.notStale, .notStale, .dated])
        XCTAssertEqual(loaded.map(\.staleCount), days.map(\.staleCount))
    }

    // MARK: The cache of measured ages

    private var roots: [URL] = []

    override func tearDown() {
        for root in roots { try? FileManager.default.removeItem(at: root) }
        roots.removeAll()
        super.tearDown()
    }

    /// A data folder with one device-compliance snapshot on 2026-12-01: Macs at 3, 40 and 90
    /// days.
    private func dataDir() throws -> (dir: URL, snapshot: URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-active-\(UUID().uuidString)", isDirectory: true)
        roots.append(dir)
        let folder = dir.appendingPathComponent("device-compliance", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let rows: [[String: Any]] = [3, 40, 90].enumerated().map { index, age in
            ["name": "Mac-\(index)", "serial": "S\(index)", "managed": true, "stale": false,
             "days_since_contact": "\(age)"]
        }
        let file = folder.appendingPathComponent("device-compliance_20261201T120000.json")
        try JSONSerialization.data(withJSONObject: rows).write(to: file)
        return (dir, file)
    }

    /// The stale-ages memory of `dir` with one entry for `snapshot` as a build before the
    /// active verdict wrote it: one Mac at 5 days, none of the three new keys.
    private func plantOldShapeEntry(for snapshot: URL, in dir: URL) throws {
        try plantEntry(["days": ["5": 1], "older": 0, "flagged": 0], for: snapshot, in: dir,
                       version: nil)
    }

    /// `entry` under the key a load of `version` reads (the current one, or `nil` for the key
    /// from before versions began).
    private func plantEntry(
        _ entry: [String: Any], for snapshot: URL, in dir: URL,
        version: Int? = StaleAgesStore.version
    ) throws {
        let key = StaleAgesStore.key(
            snapshot, computers: nil, basis: [.checkIn], in: dir, version: version)
        let folder = AppSupport.directory().appendingPathComponent("stale-ages", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent(PerMacStoreKey.forDataDir(dir) + ".json")
        try JSONSerialization.data(withJSONObject: [key: entry]).write(to: file)
        roots.append(file)
    }

    /// `entry` under a key written out in full, as a build before the path key wrote it.
    private func plantRawEntry(
        _ entry: [String: Any], key: String, in dir: URL
    ) throws {
        let folder = AppSupport.directory().appendingPathComponent("stale-ages", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent(PerMacStoreKey.forDataDir(dir) + ".json")
        try JSONSerialization.data(withJSONObject: [key: entry]).write(to: file)
        roots.append(file)
    }

    /// The keys of the stale-ages memory file of `dir`.
    private func storedKeys(for dir: URL) throws -> Set<String> {
        let file = AppSupport.directory().appendingPathComponent("stale-ages", isDirectory: true)
            .appendingPathComponent(PerMacStoreKey.forDataDir(dir) + ".json")
        let held = try XCTUnwrap(try JSONSerialization.jsonObject(
            with: Data(contentsOf: file)) as? [String: Any])
        return Set(held.keys)
    }

    func testACachedMeasurementWithoutTheSplitIsMeasuredAgainWhenThereIsTime() throws {
        let (dir, snapshot) = try dataDir()
        try plantOldShapeEntry(for: snapshot, in: dir)
        let rule = StaleRule(days: 30)
        let served = try XCTUnwrap(TrendStore.snapshotStaleAges(
            days: ["2026-12-01"], rule: rule, dataDir: dir, budget: 0)["2026-12-01"])
        XCTAssertEqual(served.total, 1, "no time: the old entry serves, so a screen never waits")
        XCTAssertNil(served.future)
        let measured = try XCTUnwrap(TrendStore.snapshotStaleAges(
            days: ["2026-12-01"], rule: rule, dataDir: dir)["2026-12-01"])
        XCTAssertEqual(measured.total, 3)
        XCTAssertEqual(measured.active(atDays: 30), 1)
        let kept = try XCTUnwrap(TrendStore.snapshotStaleAges(
            days: ["2026-12-01"], rule: rule, dataDir: dir, budget: 0)["2026-12-01"])
        XCTAssertEqual(kept, measured, "the new measurement replaced the old entry")
        // The first load served the old entry and kept it in the process's memory; the second
        // load's save merges over that memory, which never deletes, so the drop must reach it.
        XCTAssertEqual(
            try storedKeys(for: dir),
            [StaleAgesStore.key(snapshot, computers: nil, basis: [.checkIn], in: dir)],
            "one entry per snapshot and basis: the old key is gone from the file")
    }

    /// Two different files can share a name and a size: a nested snapshot and a flat one of the
    /// same name. The cache is keyed on the path under the data folder, so the file measured
    /// first never answers for the one that replaced it.
    func testAFileOfTheSameNameAndSizeAtAnotherPathIsMeasuredNotServedFromTheCache() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-active-\(UUID().uuidString)", isDirectory: true)
        roots.append(dir)
        func mac(age: String) throws -> Data {
            try JSONSerialization.data(withJSONObject: [
                ["name": "Mac-0", "serial": "S0", "managed": true, "stale": false,
                 "days_since_contact": age] as [String: Any],
            ])
        }
        let nested = dir.appendingPathComponent(
            "device-compliance/device-compliance_20261201T120000.json")
        try FileManager.default.createDirectory(
            at: nested.deletingLastPathComponent(), withIntermediateDirectories: true)
        try mac(age: "10").write(to: nested)
        let rule = StaleRule(days: 30)
        let first = try XCTUnwrap(TrendStore.snapshotStaleAges(
            days: ["2026-12-01"], rule: rule, dataDir: dir)["2026-12-01"])
        XCTAssertEqual(first.active(atDays: 30), 1, "set up: a Mac 10 days out is active at 30")
        try FileManager.default.removeItem(at: nested.deletingLastPathComponent())
        let flat = dir.appendingPathComponent("device-compliance_20261201T120000.json")
        try mac(age: "40").write(to: flat)
        let second = try XCTUnwrap(TrendStore.snapshotStaleAges(
            days: ["2026-12-01"], rule: rule, dataDir: dir)["2026-12-01"])
        XCTAssertEqual(second.active(atDays: 30), 0, "a Mac 40 days out is not")
    }

    /// The version, not the shape, says whether an entry is current: one under the current key
    /// is served as it is even where it lacks the overlays, and nothing is measured again.
    func testAnEntryOfTheCurrentVersionIsNeverMeasuredAgain() throws {
        let (dir, snapshot) = try dataDir()
        try plantEntry(["days": ["5": 1], "older": 0, "flagged": 0], for: snapshot, in: dir)
        let served = try XCTUnwrap(TrendStore.snapshotStaleAges(
            days: ["2026-12-01"], rule: StaleRule(days: 30), dataDir: dir)["2026-12-01"])
        XCTAssertEqual(served.total, 1)
        XCTAssertNil(served.future)
    }

    /// A load saves only what it measured over what the folder's memory holds: a key one load
    /// forgot stays gone when another load, opened before it and never touching that key, saves.
    func testASaveDoesNotPutBackAKeyAnotherLoadForgot() throws {
        let (dir, snapshot) = try dataDir()
        try plantOldShapeEntry(for: snapshot, in: dir)
        let legacy = StaleAgesStore.key(
            snapshot, computers: nil, basis: [.checkIn], in: dir, version: nil)
        let opened = StaleAgesStore(dataDir: dir)
        XCTAssertTrue(opened.entry(legacy) != nil, "set up: the entry is in the file")
        let forgetting = StaleAgesStore(dataDir: dir)
        forgetting.forget(legacy)
        forgetting.save()
        opened.save()
        XCTAssertTrue(StaleAgesStore(dataDir: dir).entry(legacy) == nil,
                      "the load that never touched the key did not put it back")
    }

    /// An entry under the key from before versions began is measured again whatever its shape,
    /// recorded under the current key, and not kept beside it.
    func testAnEntryFromBeforeVersionsIsMeasuredAgainAndReplaced() throws {
        let (dir, snapshot) = try dataDir()
        try plantEntry(["days": ["3": 1], "older": 0, "flagged": 0, "future": 0,
                        "undated": 0, "binaryMissing": [String: Int]()],
                       for: snapshot, in: dir, version: nil)
        let measured = try XCTUnwrap(TrendStore.snapshotStaleAges(
            days: ["2026-12-01"], rule: StaleRule(days: 30), dataDir: dir)["2026-12-01"])
        XCTAssertEqual(measured.total, 3)
        XCTAssertEqual(
            try storedKeys(for: dir),
            [StaleAgesStore.key(snapshot, computers: nil, basis: [.checkIn], in: dir)])
    }

    /// An earlier build recorded a list in its envelope as a file that can never be used, under
    /// its version or, for a file flat in the data folder, under the key from before versions.
    /// This one reads it, so the day is measured.
    func testARefusalAnEarlierBuildRecordedIsMeasuredAgain() throws {
        for (version, flat) in [(3, false), (nil, true)] {
            let (dir, nested) = try dataDir()
            let rows = try JSONSerialization.jsonObject(with: Data(contentsOf: nested))
            let snapshot = flat
                ? dir.appendingPathComponent(nested.lastPathComponent) : nested
            if flat { try FileManager.default.removeItem(at: nested.deletingLastPathComponent()) }
            try JSONSerialization.data(withJSONObject: ["totalCount": 3, "results": rows])
                .write(to: snapshot)
            let folder = AppSupport.directory().appendingPathComponent(
                "stale-ages", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let file = folder.appendingPathComponent(PerMacStoreKey.forDataDir(dir) + ".json")
            let key = StaleAgesStore.key(
                snapshot, computers: nil, basis: [.checkIn], in: dir, version: version)
            try JSONSerialization.data(withJSONObject: [key: NSNull()]).write(to: file)
            roots.append(file)
            XCTAssertTrue(
                StaleAgesStore(dataDir: dir).entry(key) == .some(nil), "set up: a refusal")

            let measured = TrendStore.snapshotStaleAges(
                days: ["2026-12-01"], rule: StaleRule(days: 30), dataDir: dir)["2026-12-01"]
            XCTAssertEqual(measured?.total, 3, "version \(version ?? 0), flat: \(flat)")
            XCTAssertEqual(
                try storedKeys(for: dir),
                [StaleAgesStore.key(snapshot, computers: nil, basis: [.checkIn], in: dir)])
        }
    }

    /// A key an earlier build wrote names the file by its name alone, whatever folder it is in:
    /// version 2 under its tag, and before versions began with none. Neither is read as the
    /// current entry of a nested file, and both are gone after one load, which measures again.
    func testAnEntryKeyedByFileNameAloneIsDroppedAndMeasuredAgain() throws {
        for tag in ["|v2", ""] {
            let (dir, snapshot) = try dataDir()
            let size = try XCTUnwrap(
                FileManager.default.attributesOfItem(atPath: snapshot.path)[.size] as? Int)
            try plantRawEntry(
                ["days": ["5": 1], "older": 0, "flagged": 0],
                key: "\(snapshot.lastPathComponent):\(size)||checkIn\(tag)", in: dir)
            let measured = try XCTUnwrap(TrendStore.snapshotStaleAges(
                days: ["2026-12-01"], rule: StaleRule(days: 30), dataDir: dir)["2026-12-01"])
            XCTAssertEqual(measured.total, 3, "tag `\(tag)`: measured, not served from the old key")
            XCTAssertEqual(
                try storedKeys(for: dir),
                [StaleAgesStore.key(snapshot, computers: nil, basis: [.checkIn], in: dir)],
                "tag `\(tag)`: the old key is gone")
        }
    }

    /// A remembered measurement with a count past the range is dropped when the memory is read,
    /// and measured again: the sums over it would otherwise trap. Every other key is present, so
    /// only the range check can discard it.
    func testARememberedMeasurementWithACountPastTheRangeIsMeasuredAgain() throws {
        let (dir, snapshot) = try dataDir()
        let big = 9_223_372_036_854_775_807
        try plantEntry(["days": ["3": big], "older": big, "flagged": 0, "future": 0,
                        "undated": 0, "binaryMissing": [String: Int]()], for: snapshot, in: dir)
        let measured = try XCTUnwrap(TrendStore.snapshotStaleAges(
            days: ["2026-12-01"], rule: StaleRule(days: 30), dataDir: dir)["2026-12-01"])
        XCTAssertEqual(measured.total, 3)
        XCTAssertTrue(measured.countsAreInRange)
    }

    /// A re-measure whose read fails serves the entry it had: the recount does not stop at the
    /// day, and nothing is recorded, so a later load tries again.
    func testAFailedReMeasureServesTheOldEntry() throws {
        let (dir, snapshot) = try dataDir()
        try plantOldShapeEntry(for: snapshot, in: dir)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: snapshot.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: snapshot.path) }
        let served = try XCTUnwrap(TrendStore.snapshotStaleAges(
            days: ["2026-12-01"], rule: StaleRule(days: 30), dataDir: dir)["2026-12-01"])
        XCTAssertEqual(served.total, 1)
        XCTAssertNil(served.future)
    }
}
