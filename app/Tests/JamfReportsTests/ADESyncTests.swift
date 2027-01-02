import XCTest
@testable import JamfReports

/// ADE sync state: what the reduction keeps, the time rule, the failing rule and its surfaces.
final class ADESyncTests: XCTestCase {

    private var dir: URL!
    private let kind = ServerHealth.adeSyncsKind
    private let now = Date(timeIntervalSince1970: 1_790_000_000)

    override func setUpWithError() throws {
        try super.setUpWithError()
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ade-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: dir.appendingPathComponent(kind), withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
        try super.tearDownWithError()
    }

    private func reduced(_ json: String) throws -> [[String: Any]]? {
        guard let out = ServerHealthReduction.reduce(kind: kind, payload: Data(json.utf8))
        else { return nil }
        return try JSONSerialization.jsonObject(with: out) as? [[String: Any]]
    }

    private func save(_ json: String, _ folder: String? = nil) throws {
        let name = folder ?? kind
        let url = dir.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try json.write(to: url.appendingPathComponent("\(name)_20260921T120000.json"),
                       atomically: true, encoding: .utf8)
    }

    private func syncs() -> [ServerHealth.ADESync]? {
        let health = ServerHealth.load(dataDir: dir, warningDays: 90, now: now)
        guard case .value(.adeSyncs(let syncs), _) = health.adeSyncs else { return nil }
        return syncs
    }

    // MARK: - Time

    func testZonelessZAndPlusZeroTimesAreOneInstant() throws {
        let expected = try XCTUnwrap(ISO8601Time.parse("2027-03-14T09:30:00.111Z"))
        for text in ["2027-03-14T09:30:00.111", "2027-03-14T09:30:00.111Z",
                     "2027-03-14T09:30:00.111+0000", "2027-03-14T09:30:00.111+00:00"] {
            XCTAssertEqual(ADESyncTime.parse(text), expected, text)
        }
        XCTAssertEqual(ADESyncTime.parse("2027-03-14T10:30:00+0100"),
                       ISO8601Time.parse("2027-03-14T09:30:00Z"))
        XCTAssertNil(ADESyncTime.parse("yesterday"))
        XCTAssertNil(ADESyncTime.parse(""))
    }

    // MARK: - Reduction

    func testTheFixtureKeepsTheNewestRowPerInstance() throws {
        let fixture = try String(contentsOf: TestFixtures.dir(
            "server-health/device-enrollment-syncs-list.json"), encoding: .utf8)
        let rows = try XCTUnwrap(try reduced(fixture))
        XCTAssertEqual(rows.count, 2)
        let first = try XCTUnwrap(rows.first { $0["instanceId"] as? String == "1" })
        XCTAssertEqual(first["syncState"] as? String, "FAILED", "the newer row wins")
        XCTAssertEqual(first["timestamp"] as? String, "2027-03-14T09:30:00Z", "read as UTC")
        let second = try XCTUnwrap(rows.first { $0["instanceId"] as? String == "2" })
        XCTAssertEqual(second["timestamp"] as? String, "2027-03-14T08:00:00Z")
        XCTAssertEqual(Set(first.keys), ["instanceId", "syncState", "timestamp"])
    }

    func testAnUnreadableTimeNeverWinsAndANumberIdIsText() throws {
        let rows = try XCTUnwrap(try reduced("""
            [{"instanceId":3,"syncState":"FAILED","timestamp":"soon","extra":1},
             {"instanceId":3,"syncState":"SUCCESSFUL","timestamp":"2027-01-01T00:00:00"},
             {"instanceId":"4","syncState":"FAILED","timestamp":"bad"},
             {"syncState":"FAILED"}, {"instanceId":"5","syncState":7}]
            """))
        let three = try XCTUnwrap(rows.first { $0["instanceId"] as? String == "3" })
        XCTAssertEqual(three["syncState"] as? String, "SUCCESSFUL")
        XCTAssertNil(three["extra"])
        let four = try XCTUnwrap(rows.first { $0["instanceId"] as? String == "4" })
        XCTAssertNil(four["timestamp"], "kept with no time")
        let five = try XCTUnwrap(rows.first { $0["instanceId"] as? String == "5" })
        XCTAssertNil(five["syncState"], "a state that is not text is left out")
        XCTAssertEqual(rows.count, 3, "a row with no instance is dropped")
    }

    func testANonListIsNotSavedAndSixtyInstancesAreCapped() throws {
        XCTAssertNil(ServerHealthReduction.reduce(kind: kind, payload: Data(#"{"a":1}"#.utf8)))
        let rows = (1...60).map { #"{"instanceId":"\#($0)","syncState":"SUCCESSFUL"}"# }
        XCTAssertEqual(try reduced("[\(rows.joined(separator: ","))]")?.count,
                       ServerHealthReduction.maxADESyncInstances)
    }

    func testTheCapKeepsAFailingInstanceAheadOfNewerSuccessfulOnes() throws {
        var rows = (1...59).map {
            #"{"instanceId":"\#($0)","syncState":"SUCCESSFUL","#
                + #""timestamp":"2027-03-14T09:30:00.000"}"#
        }
        rows.append(
            #"{"instanceId":"old","syncState":"FAILED","timestamp":"2020-01-01T00:00:00.000"}"#)
        let kept = try XCTUnwrap(try reduced("[\(rows.joined(separator: ","))]"))
        XCTAssertEqual(kept.count, ServerHealthReduction.maxADESyncInstances)
        XCTAssertEqual(kept.first?["instanceId"] as? String, "old")
    }

    func testABlankStateIsNotReportedNeverFailing() throws {
        let kept = try XCTUnwrap(try reduced("""
            [{"instanceId":"1","syncState":""},{"instanceId":"2","syncState":"  "}]
            """))
        XCTAssertTrue(kept.allSatisfy { $0["syncState"] == nil }, "\(kept)")
        for state in ["", "  "] {
            XCTAssertFalse(ServerHealth.ADESync(
                instanceId: "1", name: nil, state: state, newest: nil).isFailing,
                "a peer-written blank is not reported")
        }
    }

    func testOlderFirstAndEqualTimes() throws {
        let older = try XCTUnwrap(try reduced("""
            [{"instanceId":"1","syncState":"FAILED","timestamp":"2027-03-13T09:30:00.000"},
             {"instanceId":"1","syncState":"SUCCESSFUL","timestamp":"2027-03-14T09:30:00.000"}]
            """))
        XCTAssertEqual(older.first?["syncState"] as? String, "SUCCESSFUL", "the newer row wins")
        let tie = try XCTUnwrap(try reduced("""
            [{"instanceId":"1","syncState":"FAILED","timestamp":"2027-03-14T09:30:00.000"},
             {"instanceId":"1","syncState":"SUCCESSFUL","timestamp":"2027-03-14T09:30:00.000"}]
            """))
        XCTAssertEqual(tie.first?["syncState"] as? String, "FAILED",
                       "on a tie the first listed stays")
    }

    // MARK: - Model

    func testFailingNotReportedAndSuccessful() {
        XCTAssertTrue(ServerHealth.ADESync(
            instanceId: "1", name: nil, state: "CONNECTION_ERROR", newest: nil).isFailing)
        XCTAssertFalse(ServerHealth.ADESync(
            instanceId: "1", name: nil, state: nil, newest: nil).isFailing, "not reported")
        XCTAssertFalse(ServerHealth.ADESync(
            instanceId: "1", name: nil, state: " successful ", newest: nil).isFailing)
    }

    func testNamesComeFromTheInstancesSnapshotAndTheCountIsFailingOnly() throws {
        // Local noon, so the printed day holds in every time zone.
        let noon = ISO8601Time.string(try XCTUnwrap(Calendar.current.date(
            from: DateComponents(year: 2027, month: 3, day: 14, hour: 12))))
        try save("""
            [{"instanceId":"1","syncState":"FAILED","timestamp":"\(noon)"},
             {"instanceId":"2","syncState":"SUCCESSFUL","timestamp":"2027-03-14T08:00:00Z"}]
            """)
        try save(#"[{"id":"1","name":"Staff"}]"#, "device-enrollment-instances")
        let loaded = try XCTUnwrap(syncs())
        XCTAssertEqual(loaded.map(\.name), ["Staff", nil])
        let health = ServerHealth.load(dataDir: dir, warningDays: 90, now: now)
        XCTAssertEqual(health.adeSyncFailingFigure, 1)
        XCTAssertEqual(ServerHealth.text(for: health.adeSyncs), "1 of 2 failing")
        XCTAssertEqual(HtmlReport.adeSyncSentence(loaded[0]),
                       "ADE sync for Staff is FAILED (newest 2027-03-14).")
        XCTAssertEqual(HtmlReport.adeSyncSentence(loaded[1]).prefix(31),
                       "ADE sync for Unknown instance i")
    }

    func testAnEmptyListAndARefusalAlone() throws {
        try save("[]")
        let empty = ServerHealth.load(dataDir: dir, warningDays: 90, now: now)
        XCTAssertEqual(ServerHealth.text(for: empty.adeSyncs), "No ADE instances")
        XCTAssertEqual(empty.adeSyncFailingFigure, 0)
        try FileManager.default.removeItem(at: dir.appendingPathComponent(kind))
        StateFileStore(directory: dir.appendingPathComponent("state")).record(
            .failed(exitCode: 5), report: kind, at: now,
            cause: FailureCause(kind: .missingPermission, names: [], hint: nil, exitCode: 5))
        let refused = ServerHealth.load(dataDir: dir, warningDays: 90, now: now)
        XCTAssertEqual(refused.adeSyncs, .notPermitted([]))
        XCTAssertTrue(refused.hasAttempt)
        XCTAssertNil(refused.adeSyncFailingFigure)
    }

    func testDemoDataHasOneFailingInstance() {
        guard case .value(.adeSyncs(let syncs), _) = DemoData.serverHealth.adeSyncs else {
            return XCTFail("no demo syncs")
        }
        XCTAssertEqual(syncs.count, 2)
        XCTAssertEqual(syncs.filter(\.isFailing).map(\.name), ["Staff devices"])
        XCTAssertTrue(syncs.allSatisfy { ($0.newest ?? .distantFuture) <= DemoData.referenceDate })
    }

    // MARK: - Summary, alert and Trends

    func testTheCountMergesAndIsATrendAndAnAlertMetric() {
        func summary(_ count: Int?) -> DailySummary {
            DailySummary(
                date: "2026-06-15", totalDevices: 5, fileVaultPct: nil, compliancePct: nil,
                staleCount: nil, osCurrentPct: nil, crowdstrikePct: nil, patchPct: nil,
                source: "jamf-cli", adeSyncFailingCount: count)
        }
        let older = summary(2), fresh = summary(nil)
        XCTAssertEqual(fresh.filling(from: older).adeSyncFailingCount, 2)
        XCTAssertEqual(fresh.withEnvironment(products: nil, protect: nil, serverHealth: .init(
            adeSyncFailingCount: 1)).adeSyncFailingCount, 1)
        XCTAssertEqual(TrendStore.environmentValue(.adeSyncFailing, in: older), 2)
        XCTAssertTrue(TrendSeries.Metric.adeSyncFailing.isServerHealth)
        XCTAssertEqual(TrendSeries.Metric.adeSyncFailing.polarity, .lowerIsBetter)
        XCTAssertEqual(TrendSeries.Metric(rawValue: "adeSyncFailing"), .adeSyncFailing)
        XCTAssertEqual(AlertMetric.adeSyncFailingCount.rawValue, "ade_sync_failing_count")
        XCTAssertFalse(AlertMetric.adeSyncFailingCount.isPercentage)
        let rule = AlertRule(metric: "ade_sync_failing_count", when: "above", threshold: 0)
        XCTAssertEqual(MetricAlertEvaluator.evaluate(
            rules: [rule], current: summary(1), prior: nil).count, 1)
        XCTAssertTrue(MetricAlertEvaluator.evaluate(
            rules: [rule], current: summary(nil), prior: nil).isEmpty, "absent never fires")
    }
}
