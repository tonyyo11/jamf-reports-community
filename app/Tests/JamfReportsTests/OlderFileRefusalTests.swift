import XCTest
@testable import JamfReports

/// A size refusal belongs to the newest snapshot of a kind, the file a screen or report reads as
/// the current one. A walker that reads an older dated file (a history, a backfill, an earlier
/// round) logs a file it cannot read and names it, but leaves the kind's refusal alone: the
/// inventory is not "refused" because Tuesday's file is too big when Wednesday's was read.
final class OlderFileRefusalTests: XCTestCase {

    private var root: URL!
    private var data: URL { root.appendingPathComponent("data", isDirectory: true) }

    /// The log buffer outlives a test and file names repeat across them, so only lines written
    /// since this test began can show that it named a day.
    private var startedAt = Date()

    override func setUp() {
        startedAt = Date()
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-older-refusal-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        BoundedFile.resetSizeRefusals()
    }

    override func tearDown() {
        BoundedFile.resetSizeRefusals()
        try? FileManager.default.removeItem(at: root)
    }

    private let monday = "20261123T080000"
    private let tuesday = "20261124T080000"
    private let wednesday = "20261125T080000"

    private func file(_ kind: String, _ stamp: String) -> URL {
        data.appendingPathComponent("\(kind)/\(kind)_\(stamp).json")
    }

    private func write(_ kind: String, _ stamp: String, _ json: String = "[]") throws {
        let url = file(kind, stamp)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(json.utf8).write(to: url)
    }

    /// A file over the kind's read limit that takes no disk.
    private func oversized(_ kind: String, _ stamp: String) throws {
        let url = file(kind, stamp)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        XCTAssertTrue(FileManager.default.createFile(atPath: url.path, contents: nil))
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: UInt64(BoundedFile.limit(forKind: kind) + 1))
        try handle.close()
    }

    private func logged(containing text: String) -> Bool {
        LogBuffer.shared.snapshot(minLevel: .debug, limit: 4000).contains {
            $0.date >= startedAt && $0.message.contains(text)
        }
    }

    private let oneRow = """
        [{"title":"T","id":"1","on_latest":1,"on_other":0,"total":1,"latest":"1.0","compliance_pct":"100"}]
        """

    // MARK: - The history walkers

    /// The newest day too large is the kind's refusal, as it was before a walker named any file:
    /// the history is the only reader of the day on some surfaces. With Wednesday gone, Tuesday
    /// is the newest, the kind is refused and Monday is not read in its place.
    func testTheNewestDayTooLargeStillRefusesTheKindAtTheHistoryWalkers() throws {
        try write("patch-status", monday, oneRow)
        try oversized("patch-status", tuesday)
        _ = PatchVelocityBuilder.loadDailyRows(dataDir: data)
        XCTAssertEqual(BoundedFile.allSizeRefusals.map(\.kind), ["patch-status"])
        BoundedFile.resetSizeRefusals()
        try write("ea-results", monday)
        try oversized("ea-results", tuesday)
        _ = MSCPChartDataBuilder.buildAllSeries(
            baselines: [ComplianceBaselineConfig(
                name: "STIG", failuresCountColumn: "stig", ruleCount: nil)],
            dataDir: data, summaries: [])
        XCTAssertEqual(BoundedFile.allSizeRefusals.map(\.kind), ["ea-results"])
    }

    /// The kind's refusal belongs to the file the shared picker selects, not to the last file of
    /// the builder's own date sort: an unstamped file takes its mtime as its date and sorts after
    /// the stamped days, while the picker ranks every stamped file above it.
    func testTheRefusalGoesToThePickedFileWhenAnUnstampedFileSortsAfterIt() throws {
        try write("ea-results", monday)
        try oversized("ea-results", tuesday)
        try Data("[]".utf8).write(
            to: data.appendingPathComponent("ea-results/ea-results_staging.json"))
        _ = MSCPChartDataBuilder.buildAllSeries(
            baselines: [ComplianceBaselineConfig(
                name: "STIG", failuresCountColumn: "stig", ruleCount: nil)],
            dataDir: data, summaries: [])
        XCTAssertEqual(BoundedFile.allSizeRefusals.map(\.kind), ["ea-results"])
    }

    /// Monday and Wednesday are read, Tuesday is left out of the history by name in the log, and
    /// nothing says the patch-status snapshot was refused: Wednesday's was read.
    func testTheVelocityHistorySkipsAnOversizedDayWithoutRefusingTheKind() throws {
        try write("patch-status", monday, oneRow)
        try oversized("patch-status", tuesday)
        try write("patch-status", wednesday, oneRow)
        XCTAssertEqual(PatchVelocityBuilder.loadDailyRows(dataDir: data).count, 2)
        XCTAssertEqual(BoundedFile.allSizeRefusals, [])
        XCTAssertNil(BoundedFile.refusalSentence(forAnyOf: ["patch-status"]))
        XCTAssertTrue(
            logged(containing: "patch-status_\(tuesday).json not read: over 64 MB"),
            "the skipped day is named in the log")
    }

    /// With Wednesday gone Tuesday is the newest day, and the walker's own read of it is still the
    /// history's, not the kind's: the loader that reads the newest file is the one that records.
    func testTheNewestFileOfTheKindStillRecordsWhenItsLoaderReadsIt() throws {
        try write("patch-status", monday, oneRow)
        try oversized("patch-status", tuesday)
        let url = try XCTUnwrap(FileManager.newestJSONFile(
            in: data.appendingPathComponent("patch-status", isDirectory: true)))
        XCTAssertEqual(url.lastPathComponent, "patch-status_\(tuesday).json")
        XCTAssertNil(BoundedFile.readNewestSnapshotLogged(
            url, kind: ["patch-status"], inside: data))
        XCTAssertEqual(BoundedFile.allSizeRefusals.map(\.kind), ["patch-status"])
    }

    /// The log line that names the skipped file, with the limit of its kind.
    private func skippedDayIsNamed(_ kind: String, _ stamp: String) -> Bool {
        let megabytes = BoundedFile.limit(forKind: kind) / 1_048_576
        return logged(containing: "\(kind)_\(stamp).json not read: over \(megabytes) MB")
    }

    /// The worked example: the computers folder holds Monday, an oversized Tuesday and Wednesday.
    /// A walker over every day's file reads Monday and Wednesday, logs Tuesday by name, and the
    /// inventory is not refused: Wednesday, the newest, was read.
    @MainActor
    func testTheDiagnosticSeedWalksPastAnOversizedComputersDayWithoutRefusingTheKind() throws {
        let row = #"[{"serialNumber":"SERIAL-ABC123"}]"#
        try write("computers", monday, row)
        try oversized("computers", tuesday)
        try write("computers", wednesday, row)
        XCTAssertEqual(DiagnosticRedactor().seedFromWorkspace(data), 1)
        XCTAssertEqual(BoundedFile.allSizeRefusals, [])
        XCTAssertNil(BoundedFile.refusalSentence(forAnyOf: ["computers"]))
        XCTAssertTrue(skippedDayIsNamed("computers", tuesday))
    }

    /// With Wednesday gone Tuesday is the newest: the kind is refused and Monday is not used.
    func testWithTheNewestDayGoneTheOversizedDayIsTheKindsRefusal() throws {
        try write("computers", monday, "[]")
        try oversized("computers", tuesday)
        let url = try XCTUnwrap(CoreDashboard.newestSnapshot(names: ["computers"], dataDir: data))
        XCTAssertEqual(url.lastPathComponent, "computers_\(tuesday).json")
        XCTAssertNil(BoundedFile.readNewestSnapshotLogged(
            url, kind: ["computers"], inside: data))
        XCTAssertEqual(BoundedFile.allSizeRefusals.map(\.kind), ["computers"])
    }

    /// The MSCP series reads every day's file: Tuesday's is named, and the kind is not refused
    /// while Wednesday's, the newest, was read.
    func testTheMSCPSeriesNamesAnOlderOversizedDayWithoutRefusingTheKind() throws {
        try write("ea-results", monday)
        try oversized("ea-results", tuesday)
        try write("ea-results", wednesday)
        _ = MSCPChartDataBuilder.buildAllSeries(
            baselines: [ComplianceBaselineConfig(
                name: "STIG", failuresCountColumn: "stig", ruleCount: nil)],
            dataDir: data, summaries: [])
        XCTAssertEqual(BoundedFile.allSizeRefusals, [], "Tuesday is not the newest day")
        XCTAssertTrue(skippedDayIsNamed("ea-results", tuesday))
    }

    /// The trend summaries: an older oversized day is skipped by name, the newest is the kind's.
    func testTheTrendSummariesNameAnOlderOversizedSummaryAndRecordOnlyTheNewest() throws {
        let folder = root.appendingPathComponent("snapshots/summaries", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        func summary(_ day: String) -> URL { folder.appendingPathComponent("summary_\(day).json") }
        func sparse(_ url: URL) throws {
            XCTAssertTrue(FileManager.default.createFile(atPath: url.path, contents: nil))
            let handle = try FileHandle(forWritingTo: url)
            try handle.truncate(atOffset: UInt64(BoundedFile.limit(for: url) + 1))
            try handle.close()
        }
        let valid = Data(#"{"date":"2026-11-23","totalDevices":1}"#.utf8)
        try valid.write(to: summary("2026-11-23"))
        try sparse(summary("2026-11-24"))
        try Data(#"{"date":"2026-11-25","totalDevices":1}"#.utf8).write(to: summary("2026-11-25"))
        let report = HtmlReport(config: ReportConfig().withDefaults(), dataDir: data)
        XCTAssertEqual(report.loadSummarySnapshots().skipped, 1)
        XCTAssertEqual(BoundedFile.allSizeRefusals, [], "Tuesday is not the newest day")
        try sparse(summary("2026-11-26"))
        _ = report.loadSummarySnapshots()
        XCTAssertEqual(BoundedFile.allSizeRefusals.count, 1, "the newest day is recorded")
    }

    /// The stale-age history reads each day's compliance file: Tuesday's is named and the kind is
    /// not refused, as Monday's file stands in for it.
    func testTheStaleAgeHistoryNamesAnOlderOversizedDayWithoutRefusingTheKind() throws {
        func compliance(_ stamp: String) throws {
            try write("device-compliance", stamp, """
                [{"name":"Mac","serial":"S1","managed":true,"stale":false,\
                "days_since_contact":"3"}]
                """)
        }
        try compliance(monday)
        try oversized("device-compliance", tuesday)
        try compliance(wednesday)
        _ = TrendStore.snapshotStaleAges(
            days: ["2026-11-24"], rule: StaleRule(days: 30), dataDir: data)
        XCTAssertEqual(BoundedFile.allSizeRefusals, [], "Tuesday is not the newest day")
        XCTAssertTrue(skippedDayIsNamed("device-compliance", tuesday))
    }

    func testTheCoverageDriftWalkNamesAnOlderOversizedDayAndRecordsOnlyTheNewest() throws {
        try write("ea-results", monday, "[]")
        try oversized("ea-results", tuesday)
        try write("ea-results", wednesday, "[]")
        _ = EAParseHealthService.coverageDrift(dataDir: data)
        XCTAssertEqual(BoundedFile.allSizeRefusals, [], "Tuesday is not the newest day")
        XCTAssertTrue(skippedDayIsNamed("ea-results", tuesday))
        try oversized("ea-results", wednesday)
        _ = EAParseHealthService.coverageDrift(dataDir: data)
        XCTAssertEqual(
            BoundedFile.allSizeRefusals.map(\.kind), ["ea-results"], "the newest day is recorded")
    }

    func testThePeriodReaderRecordsOnlyWhenTheDayItReadsIsTheNewest() throws {
        try write("ea-results", monday, "[]")
        try oversized("ea-results", tuesday)
        try write("ea-results", wednesday, "[]")
        let wed = try XCTUnwrap(CloudStorage.snapshotTimestamp(
            of: file("ea-results", wednesday)))
        XCTAssertNil(PeriodEAReader.load(dataDir: data, on: wed.addingTimeInterval(-86_400)))
        XCTAssertEqual(BoundedFile.allSizeRefusals, [], "Tuesday is the period's day, not the newest")
        XCTAssertTrue(skippedDayIsNamed("ea-results", tuesday))
        try oversized("ea-results", "20261126T080000")
        XCTAssertNil(PeriodEAReader.load(dataDir: data, on: .distantFuture))
        XCTAssertEqual(BoundedFile.allSizeRefusals.map(\.kind), ["ea-results"])
    }

    func testTheInstallerHistoryNamesAnOversizedDayWithoutRefusingTheKind() throws {
        try write("protect-installer", monday, "[]")
        try oversized("protect-installer", tuesday)
        try write("protect-installer", wednesday, "[]")
        let dir = data.appendingPathComponent("protect-installer", isDirectory: true)
        XCTAssertNil(ProtectAgentHealthLoader.firstSeen([9, 9, 9], in: dir, now: Date()))
        XCTAssertEqual(BoundedFile.allSizeRefusals, [])
        XCTAssertTrue(skippedDayIsNamed("protect-installer", tuesday))
    }

    /// The newest day of the installer history is the kind's: it is recorded as before.
    func testTheInstallerHistoryRecordsAnOversizedNewestDay() throws {
        try write("protect-installer", monday, "[]")
        try write("protect-installer", tuesday, "[]")
        try oversized("protect-installer", wednesday)
        let dir = data.appendingPathComponent("protect-installer", isDirectory: true)
        _ = ProtectAgentHealthLoader.firstSeen([9, 9, 9], in: dir, now: Date())
        XCTAssertEqual(BoundedFile.allSizeRefusals.map(\.kind), ["protect-installer"])
    }

    func testTheBackfillOfSchoolDevicesNamesAnOversizedDayWithoutRefusingTheKind() throws {
        try oversized("school-devices", tuesday)
        XCTAssertNil(SchoolFleetService.devicesSnapshot(
            at: file("school-devices", tuesday), inside: data))
        XCTAssertEqual(BoundedFile.allSizeRefusals, [])
        XCTAssertTrue(skippedDayIsNamed("school-devices", tuesday))
    }

    func testTheVersionDatesCarryWalkPastAnOversizedEarlierFileWithoutRecordingIt() throws {
        let kind = PatchReleaseDateService.versionDatesKind
        try write(kind, monday, "[]")
        try oversized(kind, tuesday)
        try write(kind, wednesday, "not a list")
        let read = PatchReleaseDateService.newestAndCarryable(dataDir: data, now: Date())
        guard case .unreadable = read.newest else { return XCTFail("\(read.newest)") }
        guard case .rows = read.carryable else { return XCTFail("\(read.carryable)") }
        XCTAssertEqual(BoundedFile.allSizeRefusals, [], "Tuesday is an earlier file")
        XCTAssertTrue(skippedDayIsNamed(kind, tuesday))
    }

    func testTheSummaryManifestScanNamesAnOversizedFileWithoutRefusingAKind() throws {
        try oversized("summaries", tuesday)
        let dir = data.appendingPathComponent("summaries", isDirectory: true)
        _ = SnapshotManifest.scanFlatDir(dir)
        XCTAssertEqual(BoundedFile.allSizeRefusals, [])
        XCTAssertTrue(skippedDayIsNamed("summaries", tuesday))
    }
}
