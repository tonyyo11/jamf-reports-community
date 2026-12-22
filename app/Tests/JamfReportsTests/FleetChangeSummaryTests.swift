import XCTest
@testable import JamfReports

/// The change parts of the daily summary (wave B2): schema, checks, merging and builders.
final class FleetChangeSummaryTests: XCTestCase {

    private func summary(_ extra: String = "") throws -> DailySummary {
        let json = #"{"date":"2026-11-02","totalDevices":3,"source":"jamf-cli""#
            + extra + "}"
        return try SummaryJSONParser.decode(Data(json.utf8))
    }

    private let counts = ComputerChanges(
        currentStamp: "20261102T060000", baselineStamp: "20261101T060000",
        currentCount: 3, priorCount: 2, staleDays: 30, staleBasis: ["check_in"],
        fileVaultRule: "abcd1234", joined: 1, left: 0, osChanged: 0, becameStale: 0,
        noLongerStale: 0, fileVaultOff: 1, fileVaultStoppedReporting: 0,
        unidentified: 0, ambiguous: 0)

    func testCodableRoundTrip() throws {
        var day = try summary()
        var placed = counts
        placed.scope = RecordedFleetScope.unmanagedOut
        placed.unkeyedDays = ["2026-11-02", "2026-11-01"]
        day.changes = FleetChangeSummary(
            computers: placed,
            benchmarks: BenchmarkChanges(newlyFailing: 2, notCompared: 1))
        let data = try JSONEncoder().encode(day)
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(text.contains("\"filevault_off\":1"))
        XCTAssertTrue(text.contains("\"newly_failing\":2"))
        XCTAssertTrue(text.contains("\"unkeyed_days\":[\"2026-11-02\",\"2026-11-01\"]"), text)
        XCTAssertEqual(try SummaryJSONParser.decode(data).changes, day.changes)
    }

    // MARK: - unkeyed_days

    /// A stored summary whose computers part, counted under the unmanaged scope for 2026-11-02
    /// against 2026-11-01, carries `extra`. The benchmark part beside it is the control: a bad
    /// computers part drops alone, and the day survives.
    private func stored(
        _ extra: String, scope: String? = RecordedFleetScope.unmanagedOut,
        baselineStamp: String? = "20261101T060000"
    ) throws -> DailySummary {
        let baseline = baselineStamp.map { #""baseline_stamp":"\#($0)","# } ?? ""
        let scopeKey = scope.map { #","scope":"\#($0)""# } ?? ""
        return try summary(
            #","changes":{"computers":{"current_stamp":"20261102T060000","# + baseline
                + #""current_count":3,"prior_count":2,"joined":1,"left":0"# + scopeKey + extra
                + #"},"benchmarks":{"newly_failing":2}}"#)
    }

    /// The part is dropped, the rest of the stored summary is not.
    private func assertPartDropped(
        _ extra: String, _ why: String, scope: String? = RecordedFleetScope.unmanagedOut,
        baselineStamp: String? = "20261101T060000"
    ) throws {
        let kept = try stored(extra, scope: scope, baselineStamp: baselineStamp)
        XCTAssertNil(kept.changes?.computers, why)
        XCTAssertEqual(kept.changes?.benchmarks?.newlyFailing, 2, "the benchmark part: \(why)")
        XCTAssertEqual(kept.totalDevices, 3, "the day: \(why)")
    }

    func testStoredDaysPlacedByTheListAloneAreKept() throws {
        XCTAssertEqual(try stored(#","unkeyed_days":["2026-11-02","2026-11-01"]"#)
            .changes?.computers?.unkeyedDays, ["2026-11-02", "2026-11-01"])
        let one = try stored(#","unkeyed_days":["2026-11-01"]"#)
        XCTAssertEqual(one.changes?.computers?.unkeyedDays, ["2026-11-01"],
                       "one day keyed by the list alone and one not")
        XCTAssertEqual(one.changes?.benchmarks?.newlyFailing, 2)
    }

    func testAnAbsentOrNullDayListDecodesToNil() throws {
        for extra in ["", #","unkeyed_days":null"#] {
            let part = try XCTUnwrap(try stored(extra).changes?.computers, extra)
            XCTAssertNil(part.unkeyedDays, extra)
            XCTAssertEqual(part.joined, 1, "the part decoded: \(extra)")
        }
    }

    func testAnEmptyDayListDecodesToEmptyAndSaysNothing() throws {
        let changes = try XCTUnwrap(try stored(#","unkeyed_days":[]"#).changes)
        XCTAssertEqual(changes.computers?.unkeyedDays, [])
        let digest = try XCTUnwrap(ScheduledRunSignals.changesText(changes))
        XCTAssertTrue(digest.contains("1 enrolled"), digest)
        XCTAssertFalse(digest.contains("placed by the computers list"), digest)
    }

    func testABadDayDropsTheComputersPartAndKeepsTheRest() throws {
        for days in [#"["2026-11-02","<b>x</b>"]"#, #"["2026-13-45"]"#, #"["2026-02-30"]"#,
                     #"[""]"#] {
            try assertPartDropped(#","unkeyed_days":"# + days, days)
        }
    }

    func testAStringWhereTheDayListBelongsDropsThePart() throws {
        try assertPartDropped(#","unkeyed_days":"2026-11-02""#, "a string")
        try assertPartDropped(#","unkeyed_days":[20261102]"#, "numbers in the list")
    }

    func testMoreThanTwoDaysDropTheComputersPart() throws {
        try assertPartDropped(#","unkeyed_days":["2026-11-02","2026-11-01","2026-10-31"]"#, "three")
    }

    /// A day is claimed only for the two days the summary itself compares, whatever else it is.
    func testADayThatIsNotOneOfTheSummarysOwnDaysDropsThePart() throws {
        for days in [#"["2026-11-03"]"#, #"["2026-11-02","2026-10-31"]"#, #"["2026-12-01"]"#] {
            try assertPartDropped(#","unkeyed_days":"# + days, days)
        }
        for days in [#"["2026-11-02"]"#, #"["2026-11-01"]"#, #"["2026-11-01","2026-11-02"]"#] {
            XCTAssertEqual(try stored(#","unkeyed_days":"# + days).changes?.computers?.unkeyedDays,
                           try JSONDecoder().decode([String].self, from: Data(days.utf8)), days)
        }
    }

    func testDaysWithNoScopeDropThePart() throws {
        try assertPartDropped(#","unkeyed_days":["2026-11-02"]"#, "a day, no scope", scope: nil)
        let empty = try stored(#","unkeyed_days":[]"#, scope: nil)
        XCTAssertEqual(empty.changes?.computers?.unkeyedDays, [], "no day claims nothing")
        XCTAssertNotNil(try stored(#","unkeyed_days":["2026-11-02"]"#).changes?.computers)
    }

    /// With no baseline stamp only the current day can be confirmed.
    func testADayWithNoStampToConfirmItDropsThePart() throws {
        XCTAssertEqual(
            try stored(#","unkeyed_days":["2026-11-02"]"#, baselineStamp: nil)
                .changes?.computers?.unkeyedDays, ["2026-11-02"])
        try assertPartDropped(#","unkeyed_days":["2026-11-01"]"#, "the baseline day, no stamp",
                              baselineStamp: nil)
    }

    func testPatchPartWithoutComputersStampStillDecodes() throws {
        let day = try summary(#","changes":{"patch":{"started_failing":2}}"#)
        XCTAssertEqual(day.changes?.patch?.startedFailing, 2)
        XCTAssertNil(day.changes?.patch?.computersStamp)
        let stamped = try summary(#","changes":{"patch":{"computers_stamp":"20261102T060000"}}"#)
        XCTAssertEqual(stamped.changes?.patch?.computersStamp, "20261102T060000")
    }

    func testMalformedPartIsDroppedAlone() throws {
        let day = try summary(#","changes":{"computers":{"joined":"many"},"#
            + #""benchmarks":{"newly_failing":3}}"#)
        XCTAssertNil(day.changes?.computers)
        XCTAssertEqual(day.changes?.benchmarks?.newlyFailing, 3)
        XCTAssertEqual(day.totalDevices, 3, "the day survives")
        XCTAssertNil(try summary(#","changes":"nonsense""#).changes)
    }

    func testPatchPartRoundTripAndChecks() throws {
        var day = try summary()
        day.changes = FleetChangeSummary(patch: PatchChanges(
            currentStamp: "a", baselineStamp: "b", startedFailing: 1, stoppedFailing: 2,
            leftOut: 0, notInComputers: 1))
        let data = try JSONEncoder().encode(day)
        XCTAssertTrue(String(decoding: data, as: UTF8.self).contains("\"stopped_failing\":2"))
        XCTAssertEqual(try SummaryJSONParser.decode(data).changes, day.changes)
        let malformed = try summary(#","changes":{"patch":{"started_failing":"x"},"#
            + #""benchmarks":{"newly_failing":1}}"#)
        XCTAssertNil(malformed.changes?.patch)
        XCTAssertNotNil(malformed.changes?.benchmarks)
        XCTAssertNil(FleetChangeSummary(patch: PatchChanges(startedFailing: -1)).validated())
        var older = try summary()
        older.changes = day.changes
        XCTAssertEqual(try summary().filling(from: older).changes?.patch, day.changes?.patch)
        var fresh = try summary()
        fresh.changes = FleetChangeSummary(patch: PatchChanges(startedFailing: 0))
        XCTAssertTrue(ReportEngine.freshSummaryIsBetter(existing: try summary(), fresh: fresh))
    }

    // MARK: - patchComputerIndex

    func testPatchComputerIndex() throws {
        let landedIndex = try XCTUnwrap(ReportEngine.patchComputerIndex(
            landed: landed(), dataDir: try dataDir(baseline: nil), scanDate: at(0))).get()
        XCTAssertTrue(landedIndex.index.contains(jamfID: "1", serial: nil))
        XCTAssertEqual(landedIndex.stamp, "x", "a landed snapshot gives its own stamp")

        let rows: [[String: Any]] = [["id": "7"]]
        let dir = try dataDir(baseline: JSONSerialization.data(withJSONObject: rows))
        let fromFile = try XCTUnwrap(ReportEngine.patchComputerIndex(
            landed: nil, dataDir: dir, scanDate: at(0))).get()
        XCTAssertTrue(fromFile.index.contains(jamfID: "7", serial: nil))
        XCTAssertEqual(fromFile.stamp, GoldenFleetClock.stamp(at(-1)), "the fallback file's stamp")
        XCTAssertNil(ReportEngine.patchComputerIndex(landed: nil, dataDir: dir, scanDate: at(-2)),
                     "a file stamped after the scan is not used")
        let unreadable = try XCTUnwrap(ReportEngine.patchComputerIndex(
            landed: nil, dataDir: try dataDir(baseline: Data("{bad".utf8)), scanDate: at(0)),
            "a file that is there but does not decode is a failure, not no file")
        XCTAssertThrowsError(try unreadable.get())
        XCTAssertNil(ReportEngine.patchComputerIndex(
            landed: nil, dataDir: try dataDir(baseline: nil), scanDate: at(0)))
    }

    func testValidatedRule() {
        var unreadable = ComputerChanges(baselineUnreadable: true)
        XCTAssertTrue(unreadable.isValid)
        unreadable.joined = 1
        XCTAssertFalse(unreadable.isValid, "an unreadable baseline carries no counts")

        XCTAssertFalse(ComputerChanges(currentCount: 3, joined: 1).isValid,
                       "joined needs both totals")
        XCTAssertFalse(ComputerChanges(currentCount: 3, priorCount: 2, joined: 4).isValid)
        XCTAssertTrue(ComputerChanges(currentCount: 3, priorCount: 2, joined: 3).isValid)
        XCTAssertTrue(ComputerChanges(becameStale: 2).isValid, "no joined or left, no bound")
        XCTAssertFalse(ComputerChanges(becameStale: -1).isValid)
        XCTAssertFalse(ComputerChanges(
            osChanged: SummaryJSONParser.maxSummaryNumber + 1).isValid)
        XCTAssertFalse(BenchmarkChanges(newlyFailing: -2).isValid)
        XCTAssertNil(FleetChangeSummary(computers: ComputerChanges(left: -1)).validated())
    }

    func testFillingKeepsEachPartWhole() throws {
        var older = try summary()
        older.changes = FleetChangeSummary(
            computers: counts, benchmarks: BenchmarkChanges(newlyFailing: 5))
        var newer = try summary()
        newer.changes = FleetChangeSummary(benchmarks: BenchmarkChanges(newlyFailing: 1))
        let filled = newer.filling(from: older)
        XCTAssertEqual(filled.changes?.computers, counts)
        XCTAssertEqual(filled.changes?.benchmarks?.newlyFailing, 1)
        let plain = try summary()
        XCTAssertEqual(plain.filling(from: older).changes, older.changes,
                       "a rebuild without a part keeps the morning's")
    }

    func testFreshSummaryWithAPartIsBetter() throws {
        let existing = try summary()
        var fresh = try summary()
        XCTAssertFalse(ReportEngine.freshSummaryIsBetter(existing: existing, fresh: fresh))
        fresh.changes = FleetChangeSummary(computers: counts)
        XCTAssertTrue(ReportEngine.freshSummaryIsBetter(existing: existing, fresh: fresh))
    }

    /// A run that read no Macs never replaces a day that counted them, even with a part.
    func testAPartDoesNotReplaceADayThatCountedMacs() throws {
        let existing = try summary()
        var fresh = try SummaryJSONParser.decode(Data(
            #"{"date":"2026-11-02","totalDevices":0,"source":"jamf-cli"}"#.utf8))
        fresh.changes = FleetChangeSummary(benchmarks: BenchmarkChanges(newlyFailing: 1))
        XCTAssertFalse(ReportEngine.freshSummaryIsBetter(existing: existing, fresh: fresh))
    }

    func testFileVaultFingerprint() {
        let base = SecurityControlPolicy()
        XCTAssertEqual(base.fileVaultFingerprint, SecurityControlPolicy().fileVaultFingerprint)
        XCTAssertEqual(base.fileVaultFingerprint.count, 8)
        XCTAssertNotEqual(base.fileVaultFingerprint,
                          SecurityControlPolicy(onValues: [.fileVault: ["Pass"]])
                            .fileVaultFingerprint)
        XCTAssertNotEqual(base.fileVaultFingerprint,
                          SecurityControlPolicy(fileVaultOffHardwareEncrypted: .warning)
                            .fileVaultFingerprint)
        XCTAssertEqual(base.fileVaultFingerprint,
                       SecurityControlPolicy(sip: .ignore).fileVaultFingerprint)
    }

    // MARK: - computerChanges

    private let anchor = GoldenFleetClock.anchorNoon()
    private func at(_ day: Int) -> Date {
        GoldenFleetClock.timestamp(dayOffset: day, hour: 12, minute: 0, relativeTo: anchor)
    }

    private func landed(stamp: String = "x") -> LandedSources.LandedComputers {
        LandedSources.LandedComputers(
            stamp: stamp, date: at(0),
            snapshot: ComputerSnapshot(rows: [
                ComputerDates(jamfID: "1", fileVault: "UNENCRYPTED"),
                ComputerDates(jamfID: "2", fileVault: "ENCRYPTED")]))
    }

    /// `dashed` names the baseline the Python-era way, `yyyy-MM-ddTHHmmss`, which the snapshot
    /// reader (`CloudStorage.snapshotTimestamp`) still accepts.
    private func dataDir(baseline: Data?, dashed: Bool = false) throws -> URL {
        let root = GoldenFleetWorkspace.freshRoot()
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let dir = root.appendingPathComponent("data", isDirectory: true)
        if let baseline {
            let stamp = GoldenFleetClock.stamp(at(-1))
            let named = dashed
                ? "\(stamp.prefix(4))-\(stamp.dropFirst(4).prefix(2))-\(stamp.dropFirst(6))" : stamp
            let url = dir.appendingPathComponent("computers", isDirectory: true)
                .appendingPathComponent("computers_\(named).json")
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try baseline.write(to: url)
        }
        return dir
    }

    func testComputerChangesWithNoBaselineIsNil() throws {
        XCTAssertNil(ReportEngine.computerChanges(
            landed: landed(), dataDir: try dataDir(baseline: nil),
            rule: StaleRule(days: 30), policy: SecurityControlPolicy()))
    }

    func testComputerChangesCounts() throws {
        let rows: [[String: Any]] = [
            ["id": "1", "diskEncryption": ["fileVault2Enabled": true]],
            ["id": "3", "diskEncryption": ["fileVault2Enabled": true]],
        ]
        let changes = try XCTUnwrap(ReportEngine.computerChanges(
            landed: landed(),
            dataDir: try dataDir(baseline: JSONSerialization.data(withJSONObject: rows)),
            rule: StaleRule(days: 30), policy: SecurityControlPolicy()))
        XCTAssertEqual(changes.joined, 1)
        XCTAssertEqual(changes.left, 1)
        XCTAssertEqual(changes.fileVaultOff, 1)
        XCTAssertEqual(changes.currentCount, 2)
        XCTAssertEqual(changes.priorCount, 2)
        XCTAssertNil(changes.becameStale, "no dates: stale not compared")
        XCTAssertEqual(changes.staleBasis, ["check_in"])
        XCTAssertEqual(changes.fileVaultRule, SecurityControlPolicy().fileVaultFingerprint)
        XCTAssertEqual(changes.baselineStamp, GoldenFleetClock.stamp(at(-1)))
        XCTAssertTrue(changes.isValid)
    }

    /// A baseline a Python-era run named `computers_yyyy-MM-ddTHHmmss.json` is still the newest
    /// earlier-day snapshot. Its stamp is recorded in the one form the summary reads, so under a
    /// scope that placed the days by their rows alone the baseline day is one of the two compared
    /// and the part is not dropped as invalid.
    func testADashedLegacyBaselineStampIsRecordedAndKeepsThePart() throws {
        let rows: [[String: Any]] = [["id": "1"], ["id": "3"]]
        let changes = try XCTUnwrap(ReportEngine.computerChanges(
            landed: landed(stamp: GoldenFleetClock.stamp(at(0))),
            dataDir: try dataDir(
                baseline: JSONSerialization.data(withJSONObject: rows), dashed: true),
            rule: StaleRule(days: 30), policy: SecurityControlPolicy(),
            scope: FleetScope(excludesUnmanaged: true)))
        XCTAssertEqual(changes.baselineStamp, GoldenFleetClock.stamp(at(-1)))
        let baselineDay = try XCTUnwrap(FleetChangeSummary.day(ofStamp: changes.baselineStamp))
        XCTAssertEqual(changes.unkeyedDays?.contains(baselineDay), true,
                       "set up: the scope placed the baseline day by its rows")
        XCTAssertNotNil(FleetChangeSummary(computers: changes).validated()?.computers)
    }

    /// The file name a stamp is read from is the one `CloudStorage` lists: canonical, the dashed
    /// legacy form and its microsecond variant all give the canonical text, and a name that only
    /// ends like a stamp (a prefix glued on, a day that does not exist) gives none.
    func testASnapshotStampIsTheCanonicalTextOfEveryNameTheListingReads() {
        func stamp(_ name: String) -> String? {
            PatchReleaseDateService.snapshotStamp(of: URL(fileURLWithPath: "/d/\(name).json"))
        }
        XCTAssertEqual(stamp("computers_20261201T120000"), "20261201T120000")
        XCTAssertEqual(stamp("computers_2026-12-01T120000"), "20261201T120000")
        XCTAssertEqual(stamp("computers_2026-12-01T120000123456"), "20261201T120000")
        XCTAssertNil(stamp("computers_x20261201T120000"))
        XCTAssertNil(stamp("computers_x2026-12-01T120000"))
        XCTAssertNil(stamp("computers_2026-13-01T120000"))
        XCTAssertNil(stamp("computers_20261201"))
        XCTAssertNil(stamp("computers"))
    }

    func testAMacThatTurnedUnmanagedLeftScopeAndWasNotRemoved() {
        let scope = FleetScope(excludesUnmanaged: true)
        let now = Date()
        func mac(_ id: String, _ state: String) -> ComputerDates {
            ComputerDates(jamfID: id, name: "Mac-\(id)", managedState: state)
        }
        let prior = ComputerSnapshot(rows: [mac("1", "true"), mac("2", "true"), mac("3", "false")])
        let current = ComputerSnapshot(rows: [mac("1", "true"), mac("2", "false"), mac("3", "true")])
        func drift(_ scope: FleetScope) -> SnapshotFleetDrift {
            SnapshotFleetDrift(
                current: current, currentAt: now, prior: prior, priorAt: now.addingTimeInterval(-86_400),
                rule: StaleRule(days: 30), policy: SecurityControlPolicy(), scope: scope)
        }
        let on = drift(scope)
        XCTAssertEqual(on.left.count, 0, "Mac 2 is still enrolled: not removed")
        XCTAssertEqual(on.joined.count, 0, "Mac 3 was in the fleet yesterday: not enrolled")
        XCTAssertEqual(on.leftScope.map(\.jamfID), ["2"])
        XCTAssertEqual(on.enteredScope.map(\.jamfID), ["3"])
        let off = drift(.whole)
        XCTAssertTrue(off.leftScope.isEmpty && off.enteredScope.isEmpty)
        XCTAssertTrue(off.left.isEmpty && off.joined.isEmpty)
    }

    func testTheDigestNamesLeftScopeOnlyUnderTheScope() throws {
        var changes = counts
        changes.leftScope = 2
        changes.enteredScope = 0
        changes.scope = RecordedFleetScope.unmanagedOut
        let clause = ScheduledRunSignals.changesText(FleetChangeSummary(computers: changes))
        XCTAssertTrue(clause?.contains("2 left scope") == true, clause ?? "nil")
        changes.scope = nil
        changes.leftScope = nil
        changes.enteredScope = nil
        let off = try XCTUnwrap(
            ScheduledRunSignals.changesText(FleetChangeSummary(computers: changes)))
        XCTAssertFalse(off.contains("scope"), off)
        XCTAssertFalse(off.contains("not measured"), "no phantom unmeasured counts")
    }

    func testOverLimitBaselineIsUnreadable() throws {
        let rows: [[String: Any]] = [["id": "1"]]
        let changes = try XCTUnwrap(ReportEngine.computerChanges(
            landed: landed(),
            dataDir: try dataDir(baseline: JSONSerialization.data(withJSONObject: rows)),
            rule: StaleRule(days: 30), policy: SecurityControlPolicy(), readLimit: 4))
        XCTAssertEqual(changes.baselineUnreadable, true)
        XCTAssertEqual(changes.baselineUnreadableReason, .tooLarge)
        XCTAssertNil(changes.joined)
        XCTAssertTrue(changes.isValid)
    }

    /// A benchmark or patch file that is there but cannot be read is stored as unreadable and
    /// logged once, never dropped as if there were no earlier file.
    func testUnreadableBenchmarkAndPatchFilesAreStoredAndLogged() throws {
        let dir = try dataDir(baseline: JSONSerialization.data(withJSONObject: [["id": "1"]]))
        func write(_ kind: String, _ day: Int, _ text: String) throws {
            let url = dir.appendingPathComponent(kind, isDirectory: true)
                .appendingPathComponent("\(kind)_\(GoldenFleetClock.stamp(at(day))).json")
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        try write("compliance-rules", -1, "{bad")
        try write("compliance-rules", 0, #"[{"benchmark":"CIS","ruleId":"r1","failed":1}]"#)
        try write(PatchFailureDrift.kind, -7, "{bad")
        try write(PatchFailureDrift.kind, 0, "[]")
        let benchmarks = try XCTUnwrap(ReportEngine.benchmarkChanges(dataDir: dir, landedStamp: at(0)))
        XCTAssertEqual(benchmarks.baselineUnreadable, true)
        XCTAssertEqual(benchmarks.baselineUnreadableReason, .undecodable)
        XCTAssertNil(benchmarks.newlyFailing)
        let patch = try XCTUnwrap(ReportEngine.patchChanges(
            dataDir: dir, landedStamp: at(0), landed: landed()))
        XCTAssertEqual(patch.baselineUnreadable, true)
        XCTAssertNil(patch.startedFailing)

        let landedSources = LandedSources()
        landedSources.complianceRulesStamp = at(0)
        landedSources.patchFailuresStamp = at(0)
        let lines = LineSink()
        let summary = ReportEngine.fleetChanges(
            landed: landedSources, dataDir: dir, config: ReportConfig(), onLine: lines.append)
        XCTAssertEqual(summary?.benchmarks?.baselineUnreadable, true)
        XCTAssertEqual(lines.texts.filter { $0.hasPrefix("[warn] change counts:") }.count, 2,
                       "\(lines.texts)")
    }

    func testUndecodableBaselineIsUnreadable() throws {
        let changes = try XCTUnwrap(ReportEngine.computerChanges(
            landed: landed(), dataDir: try dataDir(baseline: Data("{not json".utf8)),
            rule: StaleRule(days: 30), policy: SecurityControlPolicy()))
        XCTAssertEqual(changes.baselineUnreadableReason, .undecodable)
    }
}

private final class LineSink: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []
    var append: @Sendable (CLIBridge.LogLine) -> Void {
        { line in self.lock.lock(); defer { self.lock.unlock() }; self.lines.append(line.text) }
    }
    var texts: [String] { lock.lock(); defer { lock.unlock() }; return lines }
}
