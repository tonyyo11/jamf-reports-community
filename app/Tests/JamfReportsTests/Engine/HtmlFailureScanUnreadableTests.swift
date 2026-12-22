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
}
