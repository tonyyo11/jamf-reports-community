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
        // Both orders: the newer file is under the spelling listed last, then under the first.
        for (older, newer, kind) in [
            ("computers", "computers-list", "computers"),
            ("computers-list", "computers", "computers"),
            ("computers_list", "computers-list", "computers"),
            ("device-compliance", "device_compliance", "device-compliance"),
            ("device_compliance", "device-compliance", "device-compliance"),
            ("inventory-summary", "inventory_summary", "inventory-summary"),
            ("inventory_summary", "inventory-summary", "inventory-summary"),
            ("patch-device-failures", "patch-failures", "patch-device-failures"),
            ("patch-failures", "patch_device_failures", "patch-device-failures"),
            ("update-device-failures", "update_device_failures", "update-device-failures"),
            ("update_device_failures", "update-failures", "update-device-failures"),
        ] {
            try? FileManager.default.removeItem(at: data)
            try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
            try save(older, "[{\"id\":1}]", stamp: "20261201T060000")
            try save(newer, "[{\"id\":2},{\"id\":3}]", stamp: "20261202T060000")
            let rows = try ReportEngine.loadLatestSnapshotData(kind: kind, dataDir: data)
            let list = try XCTUnwrap(
                JSONSerialization.jsonObject(with: rows) as? [[String: Any]], kind)
            XCTAssertEqual(list.count, 2, "\(kind): \(newer) is newer than \(older)")
        }
    }

    /// A snapshot saved flat in the data folder (`<kind>_<stamp>.json`) is a candidate for every
    /// kind, as the workbook reads it, and its refusal is recorded like a folder's.
    func testAFlatSnapshotIsPickedWhenItIsTheNewest() throws {
        try save("computers", "[{\"id\":1}]", stamp: "20261201T060000")
        try Data("[{\"id\":2},{\"id\":3}]".utf8).write(
            to: data.appendingPathComponent("computers_20261202T060000.json"))
        let rows = try ReportEngine.loadLatestSnapshotData(kind: "computers", dataDir: data)
        XCTAssertEqual((try JSONSerialization.jsonObject(with: rows) as? [Any])?.count, 2)
    }

    /// The older file in the folder asked for gives way to nothing: a newer file under another
    /// spelling that cannot be read is the answer, so the day is recorded as absent.
    func testAnUnreadableNewestFileUnderAnotherSpellingIsNotSkippedForAnOlderOne() throws {
        try save("computers", "[{\"id\":1}]", stamp: "20261201T060000")
        try refusedFolder("computers-list", stamp: "20261202T060000")
        XCTAssertThrowsError(try ReportEngine.loadLatestSnapshotData(
            kind: "computers", dataDir: data)) {
            XCTAssertTrue($0 is BoundedFile.Failure, "a refusal of the newest file: \($0)")
        }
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

    /// A flat `computers_list_<stamp>.json` carries two spellings' prefixes and is one snapshot.
    func testAFlatFileCarryingTwoSpellingsPrefixesIsListedOnce() throws {
        try Data("[]".utf8).write(
            to: data.appendingPathComponent("computers_list_20261202T060000.json"))
        XCTAssertEqual(
            TrendStore.datedSnapshots(acrossSpellingsOf: "computers", in: data).count, 1)
        XCTAssertEqual(
            CoreDashboard.snapshotCandidates(names: CoreDashboard.computersKinds, dataDir: data).count, 1)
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
        let old = "[{\"name\":\"Old title\",\"failed\":3}]"
        try save("patch-device-failures", old, stamp: "20261201T060000")
        // Set up: the older scan's rows do load while it is the newest.
        let before = try report().loadInputs(for: Set(SectionID.allCases))
        XCTAssertEqual(before.patchFailures.count, 1)
        try save("patch-failures", "[]", stamp: "20261202T060000")
        let inputs = try report().loadInputs(for: Set(SectionID.allCases))
        XCTAssertTrue(inputs.patchFailures.isEmpty, "\(inputs.patchFailures)")
        XCTAssertTrue(inputs.unreadableFailureScans.isEmpty, "a clean scan is not unreadable")
    }

    /// The update scan follows the same rule as the patch scan, through its own spellings.
    func testTheUpdateFailureScanTakesTheNewestSpellingToo() throws {
        // The shape jamf-cli writes, which the Updates screen reads: an envelope with a total.
        func scan(_ plans: String) -> String {
            #"[{"total": 1, "status_summary": [], "error_devices": null, "plan_total": 1, "#
                + #""plan_state_summary": [], "failed_plans": [\#(plans)]}]"#
        }
        let plan = #"{"name": "Mac-1", "serial": "C02A", "device_type": "Computer", "#
            + #""os_version": "15.2", "username": "", "state": "PlanFailed", "#
            + #""action": "DOWNLOAD_INSTALL", "version": "26.1", "error": "", "last_event": ""}"#
        try save("update-device-failures", scan(plan), stamp: "20261201T060000")
        XCTAssertEqual(
            try report().loadInputs(for: Set(SectionID.allCases)).updateFailures.count, 1)
        try save("update_device_failures", scan(""), stamp: "20261202T060000")
        let clean = try report().loadInputs(for: Set(SectionID.allCases))
        XCTAssertTrue(clean.updateFailures.isEmpty, "\(clean.updateFailures)")
        XCTAssertTrue(clean.unreadableFailureScans.isEmpty)
        try refusedFolder("update-failures", stamp: "20261203T060000")
        let refused = try report().loadInputs(for: Set(SectionID.allCases))
        XCTAssertTrue(refused.updateFailures.isEmpty)
        XCTAssertEqual(refused.unreadableFailureScans, ["update"])
    }

    /// What an update scan is, pinned both ways. Every release saved jamf-cli's envelope under
    /// `update-device-failures` (the collect command is `update-status --scan-failures`), and the
    /// app's own "no update data" report is that envelope with two empty lists: both read clean.
    /// A bare `[]` and flat rows are not an update scan, as the Updates screen already says.
    func testOnlyAnEnvelopeIsAnUpdateScan() throws {
        let appsEmpty = try XCTUnwrap(
            ReportEngine.emptyUpdateReport(kind: "update-device-failures"))
        try save("update-device-failures", String(decoding: appsEmpty, as: UTF8.self),
                 stamp: "20261201T060000")
        let empty = try report().loadInputs(for: Set(SectionID.allCases))
        XCTAssertTrue(empty.updateFailures.isEmpty)
        XCTAssertTrue(empty.unreadableFailureScans.isEmpty, "the app's own empty scan is clean")
        XCTAssertTrue(CoreDashboard.isUpdateScan(try JSONSerialization.jsonObject(with: appsEmpty)))

        try save("update-device-failures", "[]", stamp: "20261202T060000")
        let bare = try report().loadInputs(for: Set(SectionID.allCases))
        XCTAssertEqual(bare.unreadableFailureScans, ["update"], "a bare [] is not an update scan")
        XCTAssertFalse(CoreDashboard.isUpdateScan([Any]()))

        try save("update-device-failures", "[{\"name\":\"Mac-1\",\"failed\":3}]",
                 stamp: "20261203T060000")
        let flat = try report().loadInputs(for: Set(SectionID.allCases))
        XCTAssertTrue(flat.updateFailures.isEmpty)
        XCTAssertEqual(flat.unreadableFailureScans, ["update"], "flat rows are not an update scan")
    }

    /// The patch scan differs: the app stores only jamf-cli's `device_failures` rows
    /// (`patchDeviceFailurePayload`), so its snapshot is a flat list and `[]` means no failures.
    func testThePatchScanIsTheAppsRowListAndAnEmptyOneIsClean() throws {
        try save("patch-device-failures", "[{\"name\":\"Old title\",\"failed\":3}]",
                 stamp: "20261201T060000")
        let rows = try report().loadInputs(for: Set(SectionID.allCases))
        XCTAssertEqual(rows.patchFailures.count, 1)
        try save("patch-device-failures", "[]", stamp: "20261202T060000")
        let clean = try report().loadInputs(for: Set(SectionID.allCases))
        XCTAssertTrue(clean.patchFailures.isEmpty)
        XCTAssertTrue(clean.unreadableFailureScans.isEmpty, "a bare [] is a clean patch scan")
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
