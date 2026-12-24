import XCTest
@testable import JamfReports

/// The change log's one store (change log step 7): month files and `mark.json` under
/// `change-log/<PerMacStoreKey>/` in a root the test owns, written only through `apply`.
final class ChangeLogStoreTests: XCTestCase {

    private var root: URL!
    private var dataDir: URL!
    private nonisolated var fm: FileManager { .default }

    override func setUpWithError() throws {
        let base = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("jrc-changelog-store-\(UUID().uuidString)", isDirectory: true)
        root = base.appendingPathComponent("support", isDirectory: true)
        dataDir = base.appendingPathComponent("data", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        try fm.createDirectory(at: dataDir, withIntermediateDirectories: true)
        root = root.resolvingSymlinksInPath()
        dataDir = dataDir.resolvingSymlinksInPath()
    }

    override func tearDownWithError() throws {
        try? fm.removeItem(at: root.deletingLastPathComponent())
    }

    // MARK: - Helpers

    private func store(
        _ workspace: String = "prod", dataDir: URL? = nil, limit: Int = BoundedFile.inventoryLimit
    ) -> ChangeLogStore {
        ChangeLogStore(
            dataDir: dataDir ?? self.dataDir, workspace: workspace, root: root, monthLimit: limit)
    }

    private var logRoot: URL { root.appendingPathComponent("change-log", isDirectory: true) }

    private func folder(_ dataDir: URL? = nil) -> URL {
        logRoot.appendingPathComponent(PerMacStoreKey.forDataDir(dataDir ?? self.dataDir),
                                       isDirectory: true)
    }

    private func change(
        _ day: String, _ key: String, _ source: DeviceSource = .jamfProComputer,
        _ fact: ChangeFact = .os
    ) -> ChangeLogLine {
        .change(ChangeLine(d: day, s: source, k: key, f: fact, a: "1", b: "2"))
    }

    private func seen(_ day: String, _ key: String, _ source: DeviceSource = .jamfProComputer)
        -> ChangeLogLine { .seen(SeenLine(d: day, s: source, k: key)) }

    private func dayLine(_ day: String, _ source: DeviceSource = .jamfProComputer)
        -> ChangeLogLine {
        .day(DayLine(d: day, s: source, st: .baseline, by: .collect, file: "f.json"))
    }

    private func edits(_ add: [ChangeLogLine]) -> ChangeLogEdits {
        var edits = ChangeLogEdits()
        for line in add { edits.add[Self.day(of: line), default: []].append(line) }
        return edits
    }

    private static func day(of line: ChangeLogLine) -> String {
        switch line {
        case .day(let v): v.d
        case .change(let v): v.d
        case .seen(let v): v.d
        }
    }

    private func lines(_ month: String, _ store: ChangeLogStore? = nil) throws -> [ChangeLogLine] {
        try (store ?? self.store()).lines(month: month).get().lines
    }

    private func mode(_ url: URL) throws -> Int {
        try (fm.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int ?? -1) & 0o777
    }

    // MARK: - Tests

    func testModesAre0700And0600() throws {
        try store().apply(edits([dayLine("2026-12-11")]))
        XCTAssertEqual(try mode(logRoot), 0o700)
        XCTAssertEqual(try mode(folder()), 0o700)
        XCTAssertEqual(try mode(folder().appendingPathComponent("2026-12.jsonl")), 0o600)
        XCTAssertEqual(try mode(folder().appendingPathComponent("mark.json")), 0o600)
    }

    func testSymlinkedMonthFileOrFolderIsRefused() throws {
        let outside = root.deletingLastPathComponent().appendingPathComponent("outside")
        try fm.createDirectory(at: outside, withIntermediateDirectories: true)
        let target = outside.appendingPathComponent("target.jsonl")
        let original = Data((String(decoding: dayLine("2026-11-03").jsonLine(), as: UTF8.self)
            + "\n").utf8)
        try original.write(to: target)

        // A month file that is a link: read refused, and a write replaces the link, not the target.
        try store().apply(edits([dayLine("2026-12-11")]))
        let link = folder().appendingPathComponent("2026-11.jsonl")
        try fm.createSymbolicLink(at: link, withDestinationURL: target)
        XCTAssertThrowsError(try store().lines(month: "2026-11").get())
        XCTAssertThrowsError(try store().apply(edits([dayLine("2026-11-04")])))
        XCTAssertEqual(try Data(contentsOf: target), original)

        // A key folder that is a link: nothing is read from it or written through it.
        try fm.removeItem(at: folder())
        try fm.createSymbolicLink(at: folder(), withDestinationURL: outside)
        try original.write(to: outside.appendingPathComponent("2026-12.jsonl"))
        XCTAssertThrowsError(try store().months().get(), "a linked folder is not an empty log")
        XCTAssertThrowsError(try store().lines(month: "2026-12").get())
        XCTAssertThrowsError(try store().apply(edits([dayLine("2026-12-12")])))
        XCTAssertEqual(try Data(contentsOf: outside.appendingPathComponent("2026-12.jsonl")),
                       original)
        XCTAssertFalse(fm.fileExists(atPath: outside.appendingPathComponent("mark.json").path))
    }

    func testApplyWithNewDaysReplacedDayKeepRekeyAndHorizonWritesEachMonthOnce() throws {
        let s = store()
        try s.apply(edits([
            dayLine("2026-10-02"), change("2026-10-02", "id:old"),
            change("2026-10-20", "udid:gone"),
            change("2026-11-05", "id:old"), change("2026-11-05", "udid:x"),
            change("2026-12-01", "udid:x"),
        ]))
        var next = edits([change("2026-12-01", "udid:y"), change("2026-11-09", "udid:z")])
        next.replaceDays = [DayKey(day: "2026-12-01", source: .jamfProComputer)]
        next.keep = [.jamfProComputer: ["udid:x", "udid:y", "udid:z", "udid:new"]]
        next.keepKinds = [.jamfProComputer: ["udid"]]
        next.rekey = [.jamfProComputer: ["id:old": "udid:new"]]
        next.horizon = [.jamfProComputer: "2026-10-10"]
        let written = try s.apply(next)

        XCTAssertEqual(written.sorted(), ["2026-10", "2026-11", "2026-12"])
        XCTAssertEqual(Set(written).count, written.count, "each month is written once")
        XCTAssertEqual(try lines("2026-10"), [], "every line is before the horizon or kept out")
        XCTAssertEqual(try lines("2026-11"), [
            change("2026-11-05", "udid:new"), change("2026-11-05", "udid:x"),
            change("2026-11-09", "udid:z"),
        ])
        XCTAssertEqual(try lines("2026-12"), [change("2026-12-01", "udid:y")],
                       "the replaced day holds only the new lines")
        XCTAssertFalse(fm.fileExists(atPath: folder().appendingPathComponent("2026-10.jsonl").path))
    }

    func testHorizonIsPerSourceAndAMonthFileGoesOnlyWhenEveryLineIsDropped() throws {
        let s = store()
        let a = change("2026-10-05", "udid:a"), b = change("2026-10-20", "serial:b", .jamfSchool)
        let c = change("2026-10-05", "serial:c", .jamfSchool)
        try s.apply(edits([a, b, c]))
        var cut = ChangeLogEdits()
        cut.horizon = [.jamfProComputer: "2026-10-10", .jamfSchool: "2026-10-10"]
        try s.apply(cut)
        XCTAssertEqual(try lines("2026-10"), [b])

        cut.horizon = [.jamfProComputer: "2026-11-01", .jamfSchool: "2026-10-10"]
        XCTAssertEqual(try s.apply(cut), [], "a source's horizon never touches another's lines")
        XCTAssertEqual(try lines("2026-10"), [b])

        cut.horizon[.jamfSchool] = "2026-11-01"
        XCTAssertEqual(try s.apply(cut), ["2026-10"])
        XCTAssertEqual(try s.months().get(), [])
    }

    func testSecondApplyWithNothingNewWritesNothing() throws {
        let s = store()
        var first = edits([change("2026-11-05", "udid:x"), change("2026-12-05", "udid:q")])
        first.horizon = [.jamfProComputer: "2026-11-01"]
        first.keep = [.jamfProComputer: ["udid:x", "udid:q"]]
        first.keepKinds = [.jamfProComputer: ["udid"]]
        XCTAssertEqual(try s.apply(first).count, 2)

        let month = folder().appendingPathComponent("2026-11.jsonl")
        let stamp = Date(timeIntervalSince1970: 1_700_000_000)
        try fm.setAttributes([.modificationDate: stamp], ofItemAtPath: month.path)
        var again = ChangeLogEdits()
        again.horizon = first.horizon
        again.keep = first.keep
        again.keepKinds = first.keepKinds
        XCTAssertEqual(try s.apply(again), [])
        XCTAssertEqual(try fm.attributesOfItem(atPath: month.path)[.modificationDate] as? Date,
                       stamp)
    }

    func testKeepDropsOnlyThatSourcesKeysWhoseKindIsInKeepKinds() throws {
        let s = store()
        try s.apply(edits([
            change("2026-12-01", "udid:out"), seen("2026-12-01", "udid:out"),
            change("2026-12-01", "udid:in"), change("2026-12-01", "id:other"),
            change("2026-12-01", "udid:out", .jamfProMobile),
            dayLine("2026-12-01"),
        ]))
        var drop = edits([change("2026-12-02", "udid:in")])
        drop.keep = [.jamfProComputer: ["udid:in"]]
        drop.keepKinds = [.jamfProComputer: ["udid"]]
        try s.apply(drop)
        XCTAssertEqual(try lines("2026-12"), [
            change("2026-12-01", "udid:in"), change("2026-12-01", "id:other"),
            change("2026-12-01", "udid:out", .jamfProMobile), dayLine("2026-12-01"),
            change("2026-12-02", "udid:in"),
        ], "a kind on neither day, another source and the day line stay")
    }

    func testKeepReachesAnOlderMonthOnlyWhenTheScanAsksForEveryMonth() throws {
        let s = store()
        try s.apply(edits([change("2026-11-01", "udid:out"), change("2026-11-01", "udid:in")]))
        var keepOnly = ChangeLogEdits()
        keepOnly.keep = [.jamfProComputer: ["udid:in"]]
        keepOnly.keepKinds = [.jamfProComputer: ["udid"]]
        XCTAssertEqual(try s.apply(keepOnly), [], "keep alone touches no month it is not writing")
        XCTAssertEqual(try lines("2026-11").count, 2)

        keepOnly.scanAllMonths = true
        XCTAssertEqual(try s.apply(keepOnly), ["2026-11"])
        XCTAssertEqual(try lines("2026-11"), [change("2026-11-01", "udid:in")])
    }

    func testSourceWithNoKeepEntryIsLeftAlone() throws {
        let s = store()
        let line = change("2026-12-01", "udid:out", .jamfProMobile)
        try s.apply(edits([line]))
        var other = edits([change("2026-12-02", "udid:in")])
        other.keep = [.jamfProComputer: ["udid:in"]]
        other.keepKinds = [.jamfProComputer: ["udid"]]
        try s.apply(other)
        XCTAssertTrue(try lines("2026-12").contains(line))
    }

    func testMarkRoundTripsScanDayAndRetryDay() throws {
        let s = store()
        XCTAssertNil(s.mark)
        try s.apply(edits([dayLine("2026-12-11")]))
        XCTAssertEqual(s.mark?.workspace, "prod")
        XCTAssertEqual(s.mark?.dataDir, PerMacStoreKey.resolvedPath(dataDir))
        var mark = try XCTUnwrap(s.mark)
        mark.scanDay = "2026-12-11"
        mark.retryDay = "2026-12-10"
        try s.write(mark)
        XCTAssertEqual(store().mark, mark)
        try s.apply(edits([dayLine("2026-12-12")]))
        XCTAssertEqual(s.mark, mark, "apply leaves the throttle days alone")
    }

    func testMarkWithoutThemReadsAsNeverUnderSchema1() throws {
        try fm.createDirectory(at: folder(), withIntermediateDirectories: true)
        let json = #"{"schema":1,"workspace":"prod","dataDir":"/x"}"#
        try Data(json.utf8).write(to: folder().appendingPathComponent("mark.json"))
        let mark = try XCTUnwrap(store().mark)
        XCTAssertNil(mark.scanDay)
        XCTAssertNil(mark.retryDay)
        XCTAssertEqual(mark.schema, 1)
    }

    func testUnknownMarkSchemaRemovesTheFolder() throws {
        let s = store()
        try s.apply(edits([dayLine("2026-12-11")]))
        let json = #"{"schema":2,"workspace":"prod","dataDir":"/x"}"#
        try Data(json.utf8).write(to: folder().appendingPathComponent("mark.json"))
        XCTAssertNil(s.mark)
        XCTAssertTrue(fm.fileExists(atPath: folder().path), "reading never removes the log")

        // The next write starts a fresh log.
        try s.apply(edits([dayLine("2026-12-12")]))
        XCTAssertEqual(s.mark?.schema, 1)
        XCTAssertEqual(try lines("2026-12"), [dayLine("2026-12-12")])
    }

    func testMarkThatCannotBeReadKeepsTheHistoryAndStopsTheWrite() throws {
        let s = store()
        try s.apply(edits([dayLine("2026-12-11")]))
        let markURL = folder().appendingPathComponent("mark.json")
        // A folder where the file belongs reads as an I/O error, not as an absent file.
        try fm.removeItem(at: markURL)
        try fm.createDirectory(at: markURL, withIntermediateDirectories: false)
        XCTAssertNil(s.mark)
        XCTAssertEqual(try s.months().get(), ["2026-12"])
        XCTAssertThrowsError(try s.apply(edits([dayLine("2026-12-12")])))
        XCTAssertEqual(try lines("2026-12"), [dayLine("2026-12-11")])
    }

    func testMarkThatIsNotJSONIsReplacedAndTheHistoryStays() throws {
        let s = store()
        try s.apply(edits([dayLine("2026-12-11")]))
        try Data("not json".utf8).write(to: folder().appendingPathComponent("mark.json"))
        XCTAssertNil(s.mark)
        try s.apply(edits([dayLine("2026-12-12")]))
        XCTAssertEqual(s.mark?.workspace, "prod")
        XCTAssertEqual(try lines("2026-12"), [dayLine("2026-12-11"), dayLine("2026-12-12")])
    }

    func testRekeyRewritesKOfTheOlderKeysLines() throws {
        let s = store()
        try s.apply(edits([
            change("2026-10-01", "id:42"), seen("2026-11-01", "id:42"),
            change("2026-11-01", "id:42", .jamfProMobile), change("2026-12-01", "udid:a"),
        ]))
        var pair = ChangeLogEdits()
        pair.rekey = [.jamfProComputer: ["id:42": "udid:42"]]
        try s.apply(pair)
        XCTAssertEqual(try lines("2026-10"), [change("2026-10-01", "udid:42")])
        XCTAssertEqual(try lines("2026-11"), [
            seen("2026-11-01", "udid:42"), change("2026-11-01", "id:42", .jamfProMobile),
        ], "another source's key is not rewritten")
        XCTAssertEqual(try lines("2026-12"), [change("2026-12-01", "udid:a")])
    }

    func testMonthOverTheLimitReadsTooLargeAndOthersStillRead() throws {
        try store().apply(edits([
            change("2026-11-05", "udid:x"), change("2026-11-06", "udid:y"), dayLine("2026-12-05"),
        ]))
        let small = store(limit: 120)
        XCTAssertEqual(try small.months().get(), ["2026-12", "2026-11"])
        guard case .failure(let failure) = small.lines(month: "2026-11") else {
            return XCTFail("a month over the limit must not read")
        }
        XCTAssertEqual(failure.reason, .tooLarge)
        XCTAssertEqual(failure.file, "2026-11.jsonl")
        XCTAssertEqual(try lines("2026-12", small), [dayLine("2026-12-05")])
    }

    /// A month saved past what the reader takes would end the log for good: it is refused, and
    /// the month keeps what it had.
    func testAMonthThatWouldNotReadBackIsNotSaved() throws {
        let small = store(limit: 120)
        let first = change("2026-11-05", "udid:x")
        try small.apply(edits([first]))
        XCTAssertThrowsError(try small.apply(edits([
            change("2026-11-06", "udid:y"), change("2026-11-07", "udid:z"),
        ]))) {
            XCTAssertEqual($0 as? ChangeLogStoreError, .tooLarge(month: "2026-11"))
        }
        XCTAssertEqual(try lines("2026-11", small), [first])
    }

    /// One month over the limit refuses the whole apply: the months before it are not written.
    func testAnApplyOverSeveralMonthsIsRefusedBeforeAnyIsWritten() throws {
        let first = change("2026-10-05", "udid:x")
        let small = store(limit: 2 * (first.jsonLine().count + 1))
        try small.apply(edits([first]))
        XCTAssertThrowsError(try small.apply(edits([
            change("2026-10-06", "udid:y"), change("2026-11-05", "udid:x"),
            change("2026-11-06", "udid:y"), change("2026-11-07", "udid:z"),
        ]))) {
            XCTAssertEqual($0 as? ChangeLogStoreError, .tooLarge(month: "2026-11"))
        }
        XCTAssertEqual(try lines("2026-10", small), [first])
        XCTAssertEqual(try small.months().get(), ["2026-10"])
    }

    func testBackupExclusionIsSet() throws {
        try store().apply(edits([dayLine("2026-12-11")]))
        let values = try logRoot.resourceValues(forKeys: [.isExcludedFromBackupKey])
        XCTAssertEqual(values.isExcludedFromBackup, true)
    }

    func testRemoveWorkspaceRemovesOnlyThatKey() throws {
        let otherData = root.deletingLastPathComponent().appendingPathComponent("data2")
        try fm.createDirectory(at: otherData, withIntermediateDirectories: true)
        try store().apply(edits([dayLine("2026-12-11")]))
        try store("b", dataDir: otherData).apply(edits([dayLine("2026-12-11")]))

        try ChangeLogStore.removeWorkspace(dataDir: dataDir, root: root)
        XCTAssertFalse(fm.fileExists(atPath: folder().path))
        XCTAssertTrue(fm.fileExists(atPath: folder(otherData).path))
        XCTAssertNoThrow(try ChangeLogStore.removeWorkspace(dataDir: dataDir, root: root),
                         "a missing log is not an error")
    }

    func testRemoveMovedRemovesTheSameWorkspaceAtAnotherDataFolderOnly() throws {
        let moved = root.deletingLastPathComponent().appendingPathComponent("old")
        let other = root.deletingLastPathComponent().appendingPathComponent("other")
        for url in [moved, other] {
            try fm.createDirectory(at: url, withIntermediateDirectories: true)
        }
        try store().apply(edits([dayLine("2026-12-11")]))
        try store("prod", dataDir: moved).apply(edits([dayLine("2026-12-11")]))
        try store("elsewhere", dataDir: other).apply(edits([dayLine("2026-12-11")]))

        try ChangeLogStore.removeMoved(workspace: "prod", keeping: dataDir, root: root)
        XCTAssertTrue(fm.fileExists(atPath: folder().path), "the current folder stays")
        XCTAssertFalse(fm.fileExists(atPath: folder(moved).path))
        XCTAssertTrue(fm.fileExists(atPath: folder(other).path), "another workspace stays")
    }
}
