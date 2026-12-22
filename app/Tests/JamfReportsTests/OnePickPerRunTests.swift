import XCTest
@testable import JamfReports

/// One run reads one snapshot of a kind: the newest across the spellings it is saved under, the
/// way the workbook picks it, and an unreadable newest file is the answer, not a reason to read an
/// older one. The summary, the HTML report and the scope each used to pick their own.
final class OnePickPerRunTests: XCTestCase {

    private var root: URL!
    private var data: URL { root.appendingPathComponent("data", isDirectory: true) }

    override func setUpWithError() throws {
        try super.setUpWithError()
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-onepick-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        BoundedFile.resetSizeRefusals()
    }

    override func tearDownWithError() throws {
        BoundedFile.resetSizeRefusals()
        try? FileManager.default.removeItem(at: root)
        try super.tearDownWithError()
    }

    private func save(_ folder: String, _ json: String, stamp: String) throws {
        let dir = data.appendingPathComponent(folder, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data(json.utf8).write(to: dir.appendingPathComponent("\(folder)_\(stamp).json"))
    }

    private func refusedFolder(_ folder: String, stamp: String) throws {
        try FileManager.default.createDirectory(
            at: data.appendingPathComponent("\(folder)/\(folder)_\(stamp).json"),
            withIntermediateDirectories: true)
    }

    private func report(_ yaml: String = "") throws -> HtmlReport {
        HtmlReport(config: try ConfigLoader.loadFromString(yaml), dataDir: data)
    }

    private let scopeOn = "devices:\n  exclude_unmanaged: true\n"

    // MARK: - The summary's picker

    /// `computers` saved as `computers-list` by a newer jamf-cli is the newest `computers`: the
    /// summary read only the folder of that exact spelling, so it recorded an older day.
    func testTheSummaryPicksTheNewestFileAcrossTheSpellingsOfAKind() throws {
        for (older, newer, kind) in [
            ("computers", "computers-list", "computers"),
            ("device-compliance", "device_compliance", "device-compliance"),
            ("inventory-summary", "inventory_summary", "inventory-summary"),
        ] {
            try save(older, "[{\"id\":1}]", stamp: "20261201T060000")
            try save(newer, "[{\"id\":2},{\"id\":3}]", stamp: "20261202T060000")
            let rows = try ReportEngine.loadLatestSnapshotData(kind: kind, dataDir: data)
            let list = try XCTUnwrap(
                JSONSerialization.jsonObject(with: rows) as? [[String: Any]], kind)
            XCTAssertEqual(list.count, 2, "\(kind): the newer spelling's file is the one read")
        }
    }

    /// The older file in the folder asked for gives way to nothing: a newer file under another
    /// spelling that cannot be read is the answer, so the day is recorded as absent.
    func testAnUnreadableNewestFileUnderAnotherSpellingIsNotSkippedForAnOlderOne() throws {
        try save("computers", "[{\"id\":1}]", stamp: "20261201T060000")
        try refusedFolder("computers-list", stamp: "20261202T060000")
        XCTAssertThrowsError(try ReportEngine.loadLatestSnapshotData(
            kind: "computers", dataDir: data))
    }

    /// The same rule where the picker is asked for the folder's own name only.
    func testAKindWithOneSpellingStillReadsItsOwnFolder() throws {
        try save("security", "[{\"id\":1}]", stamp: "20261201T060000")
        try save("security", "[{\"id\":2},{\"id\":3}]", stamp: "20261202T060000")
        let rows = try ReportEngine.loadLatestSnapshotData(kind: "security", dataDir: data)
        XCTAssertEqual((try JSONSerialization.jsonObject(with: rows) as? [Any])?.count, 2)
    }

    /// The stale recount lists the dated snapshots of every spelling, so a day saved under the
    /// newer name is measured.
    func testTheRecountListsDatedSnapshotsOfEverySpelling() throws {
        try save("device-compliance", "[]", stamp: "20261201T060000")
        try save("device_compliance", "[]", stamp: "20261202T060000")
        let names = TrendStore.datedSnapshots(acrossSpellingsOf: "device-compliance", in: data)
            .map(\.url.lastPathComponent)
        XCTAssertEqual(
            names, ["device-compliance_20261201T060000.json", "device_compliance_20261202T060000.json"])
    }

    // MARK: - The loops that took the first spelling that read

    /// The scope's inventory summary: the newest of the two spellings, as the summary reads it.
    func testTheScreenScopeReadsTheNewestInventorySummarySpelling() throws {
        try save("inventory-summary", "[{\"os_version\":\"15.1\",\"count\":30}]",
                 stamp: "20261201T060000")
        try save("inventory_summary", "[{\"os_version\":\"15.1\",\"count\":10}]",
                 stamp: "20261202T060000")
        let run = SummaryScopeRun.screen(
            scope: FleetScope(excludesUnmanaged: true), dataDir: data, securityTotal: nil)
        XCTAssertEqual(run?.aggregate, 10)
    }

    func testTheHTMLScopeReadsTheNewestInventorySummarySpelling() throws {
        try save("inventory-summary", "[{\"os_version\":\"15.1\",\"count\":30}]",
                 stamp: "20261201T060000")
        try save("inventory_summary", "[{\"os_version\":\"15.1\",\"count\":10}]",
                 stamp: "20261202T060000")
        let html = try report(scopeOn)
        let run = html.makeScopeRun(html.loadInputs(for: Set(SectionID.allCases)))
        XCTAssertEqual(run?.aggregate, 10)
    }

    /// Today's clean scan is the newest answer: an older failure list under the other name does
    /// not show as current.
    func testACleanNewestFailureScanIsNotReplacedByAnOlderSpellingsFailures() throws {
        try save("patch-device-failures", "[{\"name\":\"Old title\",\"failed\":3}]",
                 stamp: "20261201T060000")
        try save("patch-failures", "[]", stamp: "20261202T060000")
        let inputs = try report().loadInputs(for: Set(SectionID.allCases))
        XCTAssertTrue(inputs.patchFailures.isEmpty, "\(inputs.patchFailures)")
    }

    /// A newest scan that cannot be read is said so, and the older spelling's rows stay out.
    func testAnUnreadableNewestFailureScanDoesNotFallBackToAnOlderSpelling() throws {
        try save("patch-device-failures", "[{\"name\":\"Old title\",\"failed\":3}]",
                 stamp: "20261201T060000")
        try refusedFolder("patch-failures", stamp: "20261202T060000")
        let inputs = try report().loadInputs(for: Set(SectionID.allCases))
        XCTAssertTrue(inputs.patchFailures.isEmpty)
        XCTAssertEqual(inputs.unreadableFailureScans, ["patch"])
    }
}
