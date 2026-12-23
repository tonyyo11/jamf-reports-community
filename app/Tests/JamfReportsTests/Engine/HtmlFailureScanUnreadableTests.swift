import XCTest
@testable import JamfReports

/// A failure scan whose file is there but cannot be read is said in the HTML report; an empty
/// scan and no scan are not, and neither reads as the other. The app writes `[]` for an empty
/// scan, so a saved `null` is not one.
@MainActor
final class HtmlFailureScanUnreadableTests: XCTestCase {
    private func report(
        _ files: [String: String], stamps: [String: String] = [:]
    ) throws -> HtmlReport {
        let dataDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("HtmlScanUnreadable-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dataDir) }
        for (kind, text) in files {
            let folder = dataDir.appendingPathComponent(kind, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try text.write(
                to: folder.appendingPathComponent(
                    "\(kind)_\(stamps[kind] ?? "2026-12-20T060000").json"),
                atomically: true, encoding: .utf8)
        }
        return HtmlReport(config: try ConfigLoader.loadFromString(""), dataDir: dataDir)
    }

    private func section(_ report: HtmlReport, _ inputs: HtmlReport.Inputs) -> HtmlBlock {
        report.buildRecentFailures(
            patchFailures: inputs.patchFailures, updateFailures: inputs.updateFailures,
            unreadableScans: inputs.unreadableFailureScans)
    }

    func testAnAbsentOrEmptyScanIsNotUnreadable() throws {
        for files in [[:], ["patch-device-failures": "[]"]] {
            let report = try report(files)
            let inputs = report.loadInputs(for: [.recentFailures])
            XCTAssertTrue(inputs.unreadableFailureScans.isEmpty, "\(files)")
            XCTAssertEqual(
                section(report, inputs).omission, "no patch or update failures in the snapshots")
        }
    }

    /// A plain file named like the other spelling of a scan hides nothing: the rows are listed.
    func testAStrayPlainFileBesideAScanFolderDoesNotMakeTheScanUnreadable() throws {
        let report = try report([
            "patch-device-failures": #"[{"device": "Mac-9", "serial": "S9", "policy": "Edge"}]"#,
        ])
        try Data("x".utf8).write(
            to: report.dataDir.appendingPathComponent("patch_device_failures"))
        let inputs = report.loadInputs(for: [.recentFailures])
        XCTAssertTrue(inputs.unreadableFailureScans.isEmpty)
        XCTAssertEqual(inputs.patchFailures.count, 1)
    }

    func testAScanThatCannotBeParsedOrIsNotAListIsSaidNotListedAsNone() throws {
        for text in ["not json", #"{"a": 1}"#, "[1, 2]", "null"] {
            let report = try report(["patch-device-failures": text])
            let inputs = report.loadInputs(for: [.recentFailures])
            XCTAssertEqual(inputs.unreadableFailureScans, ["patch"], text)
            let block = section(report, inputs)
            XCTAssertTrue(block.isShown, text)
            XCTAssertTrue(
                block.html.contains("The patch failure scan could not be read"), block.html)
            XCTAssertFalse(block.html.contains("Recent failures ("), "no count for no rows")
        }
    }

    func testTheOtherScansRowsStayListedBesideTheNote() throws {
        let report = try report([
            "update-device-failures": "not json",
            "patch-device-failures": #"[{"device": "Mac-9", "serial": "S9", "policy": "Edge"}]"#,
        ])
        let inputs = report.loadInputs(for: [.recentFailures])
        XCTAssertEqual(inputs.unreadableFailureScans, ["update"])
        let html = section(report, inputs).html
        XCTAssertTrue(html.contains("The update failure scan could not be read"), html)
        XCTAssertTrue(html.contains("Recent failures (1)"), html)
        XCTAssertTrue(html.contains("Mac-9"), html)
    }

    /// A file a read refuses (a link is) is unreadable too, not an absent scan.
    func testAScanFileThatARefusedReadCannotOpenIsSaid() throws {
        let report = try report([:])
        let dir = report.dataDir.appendingPathComponent("update-device-failures", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let target = report.dataDir.appendingPathComponent("elsewhere.json")
        try Data("[]".utf8).write(to: target)
        try FileManager.default.createSymbolicLink(
            at: dir.appendingPathComponent("update-device-failures_20261220T060000.json"),
            withDestinationURL: target)
        let inputs = report.loadInputs(for: [.recentFailures])
        XCTAssertEqual(inputs.unreadableFailureScans, ["update"])
    }

    /// A link or a plain file where the scan folder should be leaves no snapshot to pick, which
    /// would read as a clean scan. The workbook's tab says it cannot be read; the report does too.
    func testAScanFolderThatIsALinkOrAPlainFileIsSaidNotListedAsNone() throws {
        for asLink in [true, false] {
            let report = try report(["elsewhere": "[]"])
            let folder = report.dataDir.appendingPathComponent(
                "patch-device-failures", isDirectory: true)
            if asLink {
                try FileManager.default.createSymbolicLink(
                    at: folder,
                    withDestinationURL: report.dataDir.appendingPathComponent(
                        "elsewhere", isDirectory: true))
            } else {
                try Data("x".utf8).write(to: folder)
            }
            let inputs = report.loadInputs(for: [.recentFailures])
            XCTAssertEqual(inputs.unreadableFailureScans, ["patch"], "link: \(asLink)")
        }
    }

    /// A replaced folder hides its files, so an older file of another spelling must not stand in
    /// for today's scan: the report says the scan could not be read and lists none of its rows.
    func testAReplacedScanFolderIsNotCoveredByAnOlderSpellingsFile() throws {
        let row = #"[{"device": "Mac-9", "serial": "S9", "policy": "Edge"}]"#
        let report = try report(
            ["elsewhere": "[]", "patch-failures": row],
            stamps: ["patch-failures": "2026-12-19T060000"])
        try FileManager.default.createSymbolicLink(
            at: report.dataDir.appendingPathComponent("patch-device-failures", isDirectory: true),
            withDestinationURL: report.dataDir.appendingPathComponent(
                "elsewhere", isDirectory: true))
        let inputs = report.loadInputs(for: [.recentFailures])
        XCTAssertEqual(inputs.unreadableFailureScans, ["patch"])
        XCTAssertTrue(inputs.patchFailures.isEmpty, "the older spelling's rows are not today's")
    }

    /// The newest file of the scan, whichever spelling, is the answer: when it cannot be read it
    /// is named and an older spelling's rows are not shown as today's.
    func testAnUnreadableNewestFileIsNamedAndAnOlderSpellingsRowsAreNotShown() throws {
        let report = try report(
            ["patch-device-failures": "not json",
             "patch_device_failures": #"[{"device": "Mac-9", "serial": "S9", "policy": "Edge"}]"#],
            stamps: ["patch_device_failures": "2026-12-19T060000"])
        let inputs = report.loadInputs(for: [.recentFailures])
        XCTAssertEqual(inputs.unreadableFailureScans, ["patch"])
        XCTAssertTrue(inputs.patchFailures.isEmpty)
    }

    /// An unreadable older file does not shadow the newest spelling's rows.
    func testAnUnreadableOlderFileDoesNotHideTheNewestSpellingsRows() throws {
        let report = try report(
            ["patch-device-failures": "not json",
             "patch_device_failures": #"[{"device": "Mac-9", "serial": "S9", "policy": "Edge"}]"#],
            stamps: ["patch-device-failures": "2026-12-19T060000"])
        let inputs = report.loadInputs(for: [.recentFailures])
        XCTAssertTrue(inputs.unreadableFailureScans.isEmpty)
        XCTAssertEqual(inputs.patchFailures.count, 1)
    }

    /// The section's headline and the needs-attention list say it too, so nothing reads "0".
    func testTheHeadlineAndTheAttentionListSayTheScanCouldNotBeRead() throws {
        let report = try report(["patch-device-failures": "not json"])
        let inputs = report.loadInputs(for: [.recentFailures])
        let headline = report.groupSummary(.failures, shown: [.recentFailures], inputs: inputs)
        XCTAssertEqual(headline, "patch scan could not be read · 0 update failures")
        let items = report.attentionItems(inputs, shown: [.recentFailures]).map(\.text)
        XCTAssertTrue(
            items.contains("The patch failure scan could not be read, so its failures are not "
                + "counted."), "\(items)")
    }

    /// An update scan the Updates screen's decoder refuses is not "no update failures" here
    /// either: a summary with no failure list, a list of the wrong type, no `total`, flat rows
    /// with no envelope and an empty list (the workbook calls it no scan). None of them leaves a
    /// row in the report.
    func testAnUpdateScanTheUpdatesDecoderRefusesIsSaidNotListedAsNone() throws {
        let documents = [
            #"[{"total": 3, "status_summary": []}]"#,
            #"[{"total": 0, "error_devices": "x"}]"#,
            #"[{"error_devices": null, "failed_plans": null}]"#,
            #"[{"device": "Mac-9", "serial": "S9"}]"#,
            // A row that lacks fields the decoder needs is a refusal of the whole scan.
            #"[{"total": 1, "error_devices": [{"name": "Mac-1", "serial": "S1"}], "#
                + #""failed_plans": null}]"#,
            "[]",
        ]
        for text in documents {
            let report = try report(["update-device-failures": text])
            let inputs = report.loadInputs(for: [.recentFailures])
            XCTAssertEqual(inputs.unreadableFailureScans, ["update"], text)
            XCTAssertTrue(inputs.updateFailures.isEmpty, text)
            // Said, not only unlisted: a flat row is dropped either way, so the sentence is what
            // tells "no failures" from "not read"; and a scan not read has no source line.
            let items = report.attentionItems(inputs, shown: [.recentFailures]).map(\.text)
            XCTAssertTrue(
                items.contains("The update failure scan could not be read, so its failures are "
                    + "not counted."), "\(text): \(items)")
            XCTAssertFalse(inputs.sources.contains { $0.label == "Update device failures" }, text)
        }
    }

    /// The newest update file is the scan, as for the patch scan: one in a shape the Updates
    /// screen refuses is named, and an older spelling's valid envelope does not stand in for it.
    func testANewestUpdateFileInARefusedShapeIsNotCoveredByAnOlderEnvelope() throws {
        let report = try report(
            ["update-device-failures": #"[{"total": 3, "status_summary": []}]"#,
             "update_device_failures": Self.updateEnvelope],
            stamps: ["update_device_failures": "2026-12-19T060000"])
        let inputs = report.loadInputs(for: [.recentFailures])
        XCTAssertEqual(inputs.unreadableFailureScans, ["update"])
        XCTAssertTrue(inputs.updateFailures.isEmpty)
    }

    /// What the app writes for an update scan that found nothing (`total` 0, both lists empty) is
    /// a clean scan, not one the gate refuses.
    func testTheAppsOwnEmptyUpdateScanIsACleanScan() throws {
        let data = try XCTUnwrap(ReportEngine.emptyUpdateReport(kind: "update-device-failures"))
        let text = try XCTUnwrap(String(data: data, encoding: .utf8))
        let inputs = try report(["update-device-failures": text])
            .loadInputs(for: [.recentFailures])
        XCTAssertTrue(inputs.unreadableFailureScans.isEmpty)
        XCTAssertTrue(inputs.updateFailures.isEmpty)
    }

    /// The patch scan has no shape test beyond a list of rows, in the workbook and on the Patch
    /// screen as here, so a summary-shaped file there is read as one row. A gate for it is a
    /// decision for all three readers, not something this report picks up alone.
    func testThePatchScanIsHeldToAListOfRowsOnly() throws {
        let inputs = try report(["patch-device-failures": #"[{"total": 3, "status_summary": []}]"#])
            .loadInputs(for: [.recentFailures])
        XCTAssertTrue(inputs.unreadableFailureScans.isEmpty)
        XCTAssertEqual(inputs.patchFailures.count, 1)
    }

    /// The committed update scan the other tests build reports from is a scan in the Updates
    /// decoder's terms, so the gate does not turn a fixture-built report into "could not be read".
    func testTheCommittedUpdateScanFixtureIsAScan() throws {
        let fixture = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(
                "Fixtures/jamf-cli-data/update-device-failures/update-device-failures.json")
        let object = try JSONSerialization.jsonObject(with: Data(contentsOf: fixture))
        XCTAssertTrue(CoreDashboard.isUpdateScan(object))
    }

    /// The control: a scan in the shape jamf-cli writes is read, not said unreadable, and an
    /// envelope with no failures is a clean scan.
    func testAnUpdateScanInTheShapeJamfCLIWritesIsReadNotSaidUnreadable() throws {
        let row = #"{"name": "Mac-1", "serial": "S1", "device_type": "Mac", "os_version": "15.1", "#
            + #""username": "u", "status": "failed", "product_key": "k", "updated": "2026-12-20"}"#
        let scan = #"[{"total": 1, "status_summary": [], "error_devices": [\#(row)], "#
            + #""failed_plans": null}]"#
        let scanned = try report(["update-device-failures": scan])
        let inputs = scanned.loadInputs(for: [.recentFailures])
        XCTAssertTrue(inputs.unreadableFailureScans.isEmpty, "\(inputs.unreadableFailureScans)")
        XCTAssertEqual(inputs.updateFailures.count, 1)
        let clean = try report(["update-device-failures":
            #"[{"total": 0, "error_devices": null, "failed_plans": null}]"#])
        XCTAssertTrue(clean.loadInputs(for: [.recentFailures]).unreadableFailureScans.isEmpty)
    }

    private static let updateRow = #"{"name": "Mac-1", "serial": "S1", "device_type": "Mac", "#
        + #""os_version": "15.1", "username": "u", "status": "failed", "product_key": "k", "#
        + #""updated": "2026-12-20"}"#
    private static let updateEnvelope = #"[{"total": 1, "status_summary": [], "#
        + #""error_devices": [\#(updateRow)], "failed_plans": null}]"#

    /// The source a scan in the underscore or the legacy folder is listed under carries the first
    /// kind, the one the collection tiers know: with the folder's own spelling it has no tier, and
    /// a weekly scan ten days old would be judged by the cache limit and listed as stale.
    func testAnUnderscoreScanIsListedUnderTheKindTheTiersKnow() throws {
        let scans = [
            ("patch_device_failures", #"[{"device": "Mac-9", "serial": "S9", "policy": "Edge"}]"#,
             "Patch device failures", "patch-device-failures"),
            ("update_device_failures", Self.updateEnvelope,
             "Update device failures", "update-device-failures"),
            ("patch-failures", #"[{"device": "Mac-9", "serial": "S9", "policy": "Edge"}]"#,
             "Patch device failures", "patch-device-failures"),
            ("update-failures", Self.updateEnvelope,
             "Update device failures", "update-device-failures"),
        ]
        for (folder, text, label, kind) in scans {
            var scanned = try report([folder: text])
            scanned.now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-30T12:00:00Z"))
            let sources = scanned.loadInputs(for: [.recentFailures]).sources
            let source = try XCTUnwrap(sources.first { $0.label == label }, folder)
            XCTAssertEqual(source.kind, kind, folder)
            XCTAssertNotNil(source.date, "\(folder) has no date, so it could not be stale")
            XCTAssertTrue(scanned.staleSources(in: sources).isEmpty, "\(folder) is stale")
        }
    }

    /// The legacy `update-failures` folder is held to the same shape: an envelope is read, and
    /// flat rows are no scan. Nothing passes a flat row through as a failure.
    func testTheLegacyUpdateFolderIsReadByTheSameRules() throws {
        let flat = try report(["update-failures": #"[{"device": "Mac-9", "serial": "S9"}]"#])
            .loadInputs(for: [.recentFailures])
        XCTAssertEqual(flat.unreadableFailureScans, ["update"])
        XCTAssertTrue(flat.updateFailures.isEmpty)
        let scan = try report(["update-failures": Self.updateEnvelope])
            .loadInputs(for: [.recentFailures])
        XCTAssertTrue(scan.unreadableFailureScans.isEmpty)
        XCTAssertEqual(scan.updateFailures.count, 1)
    }
}
