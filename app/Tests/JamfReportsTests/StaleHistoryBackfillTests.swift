import XCTest
@testable import JamfReports

/// The one-time pass that gives summaries written before 2.13 their stale rule and ages, and
/// the snapshot name and instant a 2.13 summary records for its stale count.
final class StaleHistoryBackfillTests: XCTestCase {
    private var roots: [URL] = []

    override func tearDown() {
        for root in roots { try? FileManager.default.removeItem(at: root) }
        roots.removeAll()
        super.tearDown()
    }

    /// Ages 3, 31, 46 and 61 days: 3 stale at 30 days, 2 at 45.
    private let rows: [[String: Any]] = [3, 31, 46, 61].enumerated().map { index, age in
        ["name": "Mac-\(index)", "serial": "S\(index)", "id": "\(index + 1)", "managed": true,
         "stale": false, "days_since_contact": "\(age)", "os_version": "26.0",
         "last_contact": "2026-01-01T00:00:00Z"]
    }

    private func folder() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-stale-backfill-\(UUID().uuidString)", isDirectory: true)
        roots.append(dir)
        try FileManager.default.createDirectory(
            at: dir.appendingPathComponent("summaries"), withIntermediateDirectories: true)
        return dir
    }

    private func snapshot(_ day: String, in dir: URL, rows: [[String: Any]]? = nil) throws {
        let folder = dir.appendingPathComponent("data/device-compliance", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let stamp = day.replacingOccurrences(of: "-", with: "") + "T120000"
        try JSONSerialization.data(withJSONObject: rows ?? self.rows)
            .write(to: folder.appendingPathComponent("device-compliance_\(stamp).json"))
    }

    /// A day as 2.13 writes it carries its ages; one from before carries neither.
    private func summary(
        _ day: String, stale: Int, rule: StaleRule? = nil, in dir: URL, total: Int = 4,
        rows: [[String: Any]]? = nil
    ) {
        let ages = try? rule.map { rule in
            StaleAgeCounts.measure(
                try JSONDecoder().decode(
                    [DeviceComplianceRow].self,
                    from: JSONSerialization.data(withJSONObject: rows ?? self.rows)),
                rule: rule, computers: nil, now: Date()).ages
        }
        let file = dir.appendingPathComponent("summaries/summary_\(day).json")
        XCTAssertTrue(ReportEngine.writeSummaryFile(
            DailySummary(
                date: day, totalDevices: total, fileVaultPct: 50, compliancePct: nil,
                staleCount: stale, osCurrentPct: nil, crowdstrikePct: nil, patchPct: nil,
                source: "jamf-cli", staleRule: rule.map(RecordedStaleRule.init),
                staleAges: ages ?? nil),
            to: file, onLine: nil))
    }

    private func bytes(_ day: String, in dir: URL) throws -> Data {
        try Data(contentsOf: dir.appendingPathComponent("summaries/summary_\(day).json"))
    }

    @discardableResult
    private func run(
        _ dir: URL, now: Date = Date(), shouldStop: @escaping () -> Bool = { false }
    ) -> ReportEngine.StaleBackfillResult? {
        ReportEngine.backfillStaleHistoryOnce(
            dataDir: dir.appendingPathComponent("data"),
            summariesDir: dir.appendingPathComponent("summaries"), maxCacheAgeHours: 168,
            now: now, shouldStop: shouldStop, onLine: { _ in })
    }

    private func marker(_ dir: URL) -> Bool {
        FileManager.default.fileExists(atPath: dir.appendingPathComponent(
            "data/state/\(ReportEngine.staleBackfillMarker)").path)
    }

    private func parsed(_ dir: URL) -> [DailySummary] {
        SummaryJSONParser.parseDirectory(dir.appendingPathComponent("summaries"))
            .sorted { $0.date < $1.date }
    }

    /// Snapshots on 02-24 and 02-27, summaries daily 02-24 to 02-27, the newest from 2.13.
    private func workspace() throws -> URL {
        let dir = try folder()
        try snapshot("2026-02-24", in: dir)
        try snapshot("2026-02-27", in: dir)
        for day in ["2026-02-24", "2026-02-25", "2026-02-26"] { summary(day, stale: 3, in: dir) }
        summary("2026-02-27", stale: 3, rule: StaleRule(days: 30), in: dir)
        return dir
    }

    func testOlderDaysGainTheRuleAndAgesAndRecountWithoutTheirSnapshots() throws {
        let dir = try workspace()
        let newest = try bytes("2026-02-27", in: dir)
        run(dir)
        XCTAssertTrue(marker(dir))
        let days = parsed(dir)
        XCTAssertEqual(days.map { $0.staleRule?.rule }, Array(repeating: StaleRule(days: 30), count: 4))
        XCTAssertEqual(days.prefix(3).map { $0.staleAges?.count(atDays: 30) }, [3, 3, 3])
        XCTAssertTrue(days.allSatisfy { $0.activeDefinition == .dated },
                      "the backfill measures through the split, so a pre-3.0 day reads dated")
        XCTAssertEqual(try bytes("2026-02-27", in: dir), newest, "a day with a rule is not touched")
        XCTAssertEqual(days[0].fileVaultPct, 50, "every other field stays")
        // Retention removed the snapshots: a new threshold still recounts every day.
        try FileManager.default.removeItem(at: dir.appendingPathComponent("data/device-compliance"))
        let recounted = TrendStore.resolvingStale(
            days, rule: StaleRule(days: 45), dataDir: dir.appendingPathComponent("data"))
            .sorted { $0.date < $1.date }
        XCTAssertEqual(recounted.map(\.staleCount), [2, 2, 2, 2])
        XCTAssertTrue(TrendStore.definitionChangeDates(of: .stale, in: recounted).isEmpty)
        XCTAssertTrue(TrendStore.definitionChangeDates(of: .activeDevices, in: recounted).isEmpty)
        XCTAssertTrue(recounted.allSatisfy { $0.activeDefinition == .dated })
    }

    /// Spec Decision 5: a day counted again from its snapshot reads the new definition, so a Mac
    /// with no usable date that the old count included leaves Active, and with every older day
    /// counted again Trends has no definition change to mark.
    func testABackfilledDayLeavesAnUndatedMacOutOfActive() throws {
        let undated: [String: Any] = [
            "name": "Mac-4", "serial": "S4", "id": "5", "managed": true, "stale": false,
            "os_version": "26.0"]
        let five = rows + [undated]
        let dir = try folder()
        try snapshot("2026-02-24", in: dir, rows: five)
        summary("2026-02-24", stale: 3, in: dir, total: 5)
        try snapshot("2026-02-27", in: dir, rows: five)
        summary("2026-02-27", stale: 3, rule: StaleRule(days: 30), in: dir, total: 5, rows: five)
        let before = try XCTUnwrap(parsed(dir).first)
        XCTAssertEqual(before.activeDefinition, .notStale, "set up: counts every Mac not stale")
        XCTAssertEqual(before.activeDeviceCount, 2, "set up: 5 less 3 stale, the undated one in")
        run(dir)
        let after = parsed(dir)
        XCTAssertEqual(after[0].activeDefinition, .dated)
        XCTAssertEqual(after[0].activeDeviceCount, 1, "the Mac with no usable date is not counted")
        XCTAssertEqual(after[0].unagedMacs, 1)
        XCTAssertEqual(after[0].staleCount, 3, "the stale count is the one the day recorded")
        XCTAssertTrue(TrendStore.definitionChangeDates(of: .activeDevices, in: after).isEmpty)
    }

    func testTheMarkerHoldsTheRunsDayNotTheClock() throws {
        let dir = try workspace()
        let day = try XCTUnwrap(SummaryJSONParser.dateFormatter.date(from: "2026-02-28"))
        run(dir, now: day)
        let text = try String(contentsOf: dir.appendingPathComponent(
            "data/state/\(ReportEngine.staleBackfillMarker)"), encoding: .utf8)
        XCTAssertEqual(text, "2026-02-28")
    }

    func testTheReturnValueIsTheResultWhenItRanAndNilFromEachEarlyReturn() throws {
        let dir = try workspace()
        let ran = try XCTUnwrap(run(dir))
        XCTAssertTrue(ran.finished)
        XCTAssertGreaterThan(ran.written, 0)
        XCTAssertNil(run(dir), "the marker is there")
        let none = try folder()
        try snapshot("2026-02-24", in: none)
        summary("2026-02-24", stale: 3, in: none)
        XCTAssertNil(run(none), "no summary records a rule")
        let noState = try folder()
        let data = noState.appendingPathComponent("data")
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: data.appendingPathComponent("state"), withDestinationURL: noState)
        XCTAssertNil(run(noState), "the state folder is not confined to the data folder")
    }

    func testASecondRunChangesNothing() throws {
        let dir = try workspace()
        run(dir)
        let first = try ["2026-02-24", "2026-02-25", "2026-02-26"].map { try bytes($0, in: dir) }
        try FileManager.default.removeItem(at: dir.appendingPathComponent(
            "data/state/\(ReportEngine.staleBackfillMarker)"))
        run(dir)
        XCTAssertEqual(try ["2026-02-24", "2026-02-25", "2026-02-26"].map { try bytes($0, in: dir) }, first)
    }

    func testItStampsTheUpgradeRuleNotALaterOne() throws {
        // The threshold went to 45 after the first 2.13 collect: older days were counted at 30.
        let dir = try workspace()
        summary("2026-02-28", stale: 2, rule: StaleRule(days: 45), in: dir)
        run(dir)
        XCTAssertEqual(parsed(dir).first?.staleRule?.rule, StaleRule(days: 30))
    }

    func testWithNoRuleRecordedYetItWaits() throws {
        let dir = try folder()
        try snapshot("2026-02-24", in: dir)
        summary("2026-02-24", stale: 3, in: dir)
        let before = try bytes("2026-02-24", in: dir)
        run(dir)
        XCTAssertFalse(marker(dir))
        XCTAssertEqual(try bytes("2026-02-24", in: dir), before)
    }

    func testADayItsSnapshotDoesNotReproduceIsLeftAsWritten() throws {
        let dir = try workspace()
        summary("2026-02-25", stale: 9, in: dir)
        let before = try bytes("2026-02-25", in: dir)
        run(dir)
        XCTAssertEqual(try bytes("2026-02-25", in: dir), before)
        XCTAssertTrue(marker(dir), "every day was tried")
    }

    func testAFileStampedAfterItWasReadIsNotOverwritten() throws {
        // Another Mac stamped 02-25 between this pass reading the summaries and writing.
        let dir = try workspace()
        let read = parsed(dir)
        summary("2026-02-25", stale: 3, rule: StaleRule(days: 60), in: dir)
        let stamped = try bytes("2026-02-25", in: dir)
        _ = ReportEngine.backfillStaleSummaries(
            read, rule: StaleRule(days: 30), dataDir: dir.appendingPathComponent("data"),
            summariesDir: dir.appendingPathComponent("summaries"), maxCacheAgeHours: 168)
        XCTAssertEqual(try bytes("2026-02-25", in: dir), stamped)
    }

    func testAStoppedPassLeavesNoMarker() throws {
        let dir = try workspace()
        run(dir, shouldStop: { true })
        XCTAssertFalse(marker(dir))
        XCTAssertNil(parsed(dir).first?.staleRule, "nothing measured, nothing written")
        run(dir)
        XCTAssertTrue(marker(dir))
    }

    func testTheWriterNamesTheSnapshotAndInstantOfItsCount() throws {
        let dir = try folder()
        let data = dir.appendingPathComponent("data")
        try snapshot("2026-02-27", in: dir)
        let security = data.appendingPathComponent("security", isDirectory: true)
        try FileManager.default.createDirectory(at: security, withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: [["section": "summary", "data": [
            "total_devices": 4, "filevault_encrypted": 4, "sip_enabled": 4,
            "firewall_enabled": 4, "gatekeeper_enabled": 4]]])
            .write(to: security.appendingPathComponent("security_20260227T120000.json"))
        let now = try XCTUnwrap(SummaryJSONParser.dateFormatter.date(from: "2026-02-28"))
        ReportEngine(config: try ConfigLoader.loadFromString(""), dataDir: data)
            .emitSummaryJSON(summariesDir: dir.appendingPathComponent("summaries"), day: now)
        let written = try XCTUnwrap(parsed(dir).first)
        XCTAssertEqual(written.staleSource?.snapshot, "device-compliance_20260227T120000.json")
        XCTAssertNotNil(written.staleSource?.measuredAt)
    }

    func testANamedSnapshotIsUsedOutsideTheBorrowingWindow() throws {
        // 02-25's snapshot is more than 24 h before the end of 02-27, so without a name the
        // day has nothing to borrow; the summary named it, so it is measured.
        let dir = try folder()
        try snapshot("2026-02-25", in: dir)
        let data = dir.appendingPathComponent("data")
        let measuredAt = try XCTUnwrap(SummaryJSONParser.dateFormatter.date(from: "2026-02-27"))
        func found(_ source: StaleSource?) -> StaleAgeCounts? {
            TrendStore.snapshotStaleAges(
                days: ["2026-02-27"], rule: StaleRule(days: 45), dataDir: data,
                computersMaxAgeHours: 24,
                expected: ["2026-02-27": .init(rule: StaleRule(days: 30), count: 3, source: source)]
            )["2026-02-27"]
        }
        XCTAssertNil(found(nil))
        let named = StaleSource(
            snapshot: "device-compliance_20260225T120000.json", measuredAt: measuredAt)
        XCTAssertEqual(found(named)?.count(atDays: 45), 2)
        let gone = StaleSource(snapshot: "device-compliance_20260101T120000.json", measuredAt: measuredAt)
        XCTAssertNil(found(gone), "a name no listed file has falls back to the window")
    }

    func testASourceNameThatIsNotAFileNameIsDropped() throws {
        let json = #"{"date":"2026-02-27","totalDevices":4,"staleCount":3,"source":"jamf-cli","staleSource":{"snapshot":"../config.yaml","measuredAt":"2026-02-27T12:00:00Z"}}"#
        let decoded = try SummaryJSONParser.decode(Data(json.utf8))
        XCTAssertNil(decoded.staleSource)
        XCTAssertEqual(decoded.staleCount, 3, "the rest of the day still reads")
    }
}
