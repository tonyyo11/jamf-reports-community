import Foundation
import XCTest
@testable import JamfReports

/// Jamf Pro workbook tabs read from rows with the keys and types jamf-cli writes (captured
/// from a collect on 2026-11-11; the values are invented).
final class WorkbookCapturedShapeTests: XCTestCase {

    nonisolated(unsafe) private var dataDir: URL!

    override func setUpWithError() throws {
        dataDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-captured-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dataDir)
    }

    private func snapshot(_ kind: String, _ json: Any) throws {
        let dir = dataDir.appendingPathComponent(kind, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: json)
            .write(to: dir.appendingPathComponent("\(kind)_20261111T120000.json"))
    }

    /// The tab's rows below the header row named by `header`, as cell text by column.
    private func rows(
        _ tab: String, after header: String, write: (CoreDashboard) throws -> Void
    ) throws -> [[String]] {
        let workbook = Workbook()
        try write(CoreDashboard(config: ReportConfig(), dataDir: dataDir, workbook: workbook))
        let cells = try XCTUnwrap(workbook.sheet(named: tab), "no tab \(tab)").dedupedCells
        var byRow: [Int: [Int: String]] = [:]
        for cell in cells {
            switch cell.value {
            case .string(let text): byRow[cell.row, default: [:]][cell.col] = text
            case .int(let number): byRow[cell.row, default: [:]][cell.col] = String(number)
            case .blank: byRow[cell.row, default: [:]][cell.col] = ""
            default: break
            }
        }
        let ordered = byRow.sorted { $0.key < $1.key }.map { row in
            (0...(row.value.keys.max() ?? 0)).map { row.value[$0] ?? "" }
        }
        let start = try XCTUnwrap(ordered.firstIndex { $0.first == header }, "no header")
        return Array(ordered[(start + 1)...])
    }

    func testSoftwareInstallsReadsTitleVersionAndDeviceCount() throws {
        try snapshot("software-installs", [
            ["device_count": 2, "title": "Example Editor.app", "version": "4.1.0"],
            ["device_count": 1, "title": "Example Editor.app", "version": "4.0.2"],
            ["title": "No Count.app", "version": "1.0"],
        ])
        let found = try rows("Software Installs", after: "Name") { try $0.writeSoftwareInstalls() }
        XCTAssertEqual(found, [
            ["Example Editor.app", "4.1.0", "2"],
            ["Example Editor.app", "4.0.2", "1"],
            ["No Count.app", "1.0", ""],
        ], "a row without a count is blank, not 0")
    }

    func testEACoverageNamesTheMacAndFillsAUniqueSerial() throws {
        try snapshot("ea-results", [
            ["definition_id": "7", "device": "Mac-A", "ea_name": "Example EA", "value": "yes"],
            ["definition_id": "7", "device": "Twin", "ea_name": "Example EA", "value": ""],
            ["definition_id": "8", "device": "Twin", "ea_name": "Other EA", "value": "12"],
        ])
        try snapshot("computers", [
            ["id": "1", "general": ["name": "Mac-A"], "hardware": ["serialNumber": "SERA"]],
            ["id": "2", "general": ["name": "Twin"], "hardware": ["serialNumber": "SERB"]],
            ["id": "3", "general": ["name": "Twin"], "hardware": ["serialNumber": "SERC"]],
        ])
        let found = try rows("EA Coverage", after: "EA Name") { try $0.writeEACoverage() }
        XCTAssertEqual(found, [
            ["Example EA", "Mac-A", "SERA", "yes"],
            ["Example EA", "Twin", "", ""],
            ["Other EA", "Twin", "", "12"],
        ], "two Macs named Twin: no serial is guessed")
    }

    /// What `ReportEngine.emptyUpdateReport` lands when jamf-cli finds no update data.
    private let noUpdateData: [String: Any] = [
        "total": 0, "status_summary": [Any](), "plan_total": 0, "plan_state_summary": [Any](),
    ]

    func testUpdateTabsShowNoFigureWhenJamfProReportedNoUpdateData() throws {
        try snapshot("update-status", [noUpdateData])
        var failures = noUpdateData
        failures["error_devices"] = [Any]()
        failures["failed_plans"] = [Any]()
        try snapshot("update-device-failures", [failures])
        let workbook = Workbook()
        let dash = CoreDashboard(config: ReportConfig(), dataDir: dataDir, workbook: workbook)
        try dash.writeUpdateStatus()
        try dash.writeUpdateFailures()
        for tab in ["Update Status", "Update Failures"] {
            let texts = try XCTUnwrap(workbook.sheet(named: tab)).dedupedCells.compactMap {
                if case .string(let text) = $0.value { return text } else { return nil }
            }
            XCTAssertTrue(texts.contains(CoreDashboard.noUpdateDataText), tab)
            XCTAssertFalse(texts.contains("Total Devices"), tab)
            XCTAssertFalse(texts.contains("No update failures found."), tab)
        }
    }

    func testUpdateStatusKeepsTheTotalWhenThereAreStatuses() throws {
        try snapshot("update-status", [[
            "total": 3, "status_summary": [["status": "PENDING", "count": 3]],
            "plan_total": 0, "plan_state_summary": [Any](),
        ]])
        let found = try rows("Update Status", after: "Update Status") {
            try $0.writeUpdateStatus()
        }
        XCTAssertTrue(found.contains(["Total Devices", "3"]), "\(found)")
        XCTAssertTrue(found.contains(["Total Plans", "0"]), "\(found)")
    }

    private func texts(_ tab: String, _ workbook: Workbook) throws -> [String] {
        try XCTUnwrap(workbook.sheet(named: tab)).dedupedCells.compactMap {
            if case .string(let text) = $0.value { return text } else { return nil }
        }
    }

    /// A file with no `plan_total` is not "no plans": the tab keeps the figures it has and
    /// shows the dash the Updates screen shows for the plan total.
    func testAnAbsentPlanTotalShowsADashNotNoUpdateData() throws {
        try snapshot("update-status", [["total": 0, "status_summary": [Any]()]])
        let workbook = Workbook()
        try CoreDashboard(config: ReportConfig(), dataDir: dataDir, workbook: workbook)
            .writeUpdateStatus()
        let found = try texts("Update Status", workbook)
        XCTAssertFalse(found.contains(CoreDashboard.noUpdateDataText), "\(found)")
        XCTAssertTrue(found.contains("Total Plans"), "\(found)")
        XCTAssertTrue(found.contains("\u{2014}"), "\(found)")
    }

    /// The failure sheets read every spelling the HTML report reads, so a scan saved as
    /// `patch-failures` or `update_device_failures` is a scan, not a skipped tab.
    func testTheFailureSheetsReadEverySpellingOfTheirScan() throws {
        for (tab, kind) in [("Patch Failures", "patch-failures"),
                            ("Patch Failures", "patch_device_failures"),
                            ("Update Failures", "update-failures"),
                            ("Update Failures", "update_device_failures")] {
            let folder = dataDir.appendingPathComponent("case-\(kind)", isDirectory: true)
            let dir = folder.appendingPathComponent(kind, isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let target = folder.appendingPathComponent("elsewhere.json")
            try Data("[]".utf8).write(to: target)
            try FileManager.default.createSymbolicLink(
                at: dir.appendingPathComponent("\(kind)_20261111T120000.json"),
                withDestinationURL: target)
            let workbook = Workbook()
            let dash = CoreDashboard(config: ReportConfig(), dataDir: folder, workbook: workbook)
            let write = tab == "Patch Failures" ? dash.writePatchFailures : dash.writeUpdateFailures
            XCTAssertThrowsError(try write(), kind) {
                XCTAssertTrue($0 is UnreadableScanError, "\($0)")
            }
            XCTAssertTrue(
                try texts(tab, workbook).contains(CoreDashboard.scanUnreadableText), kind)
        }
    }

    /// A scan file there that a read refuses (a link is) says so on the tab, where leaving the
    /// tab out reads as a scan nobody collected; no file at all still leaves the tab out.
    func testAnUnreadableFailureScanIsSaidOnItsTabAndAnAbsentOneSkipsIt() throws {
        for (tab, kind) in [("Patch Failures", "patch-device-failures"),
                            ("Update Failures", "update-device-failures")] {
            let workbook = Workbook()
            let dash = CoreDashboard(config: ReportConfig(), dataDir: dataDir, workbook: workbook)
            let write = tab == "Patch Failures" ? dash.writePatchFailures : dash.writeUpdateFailures
            XCTAssertThrowsError(try write(), "\(tab) with no file is skipped") {
                XCTAssertTrue($0 is SheetSkippable, "\($0)")
            }
            XCTAssertNil(workbook.sheet(named: tab), "\(tab) with no file leaves no tab")

            let dir = dataDir.appendingPathComponent(kind, isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let target = dataDir.appendingPathComponent("elsewhere.json")
            try Data("[]".utf8).write(to: target)
            try FileManager.default.createSymbolicLink(
                at: dir.appendingPathComponent("\(kind)_20261111T120000.json"),
                withDestinationURL: target)
            XCTAssertThrowsError(try write(), tab) {
                XCTAssertTrue($0 is UnreadableScanError, "\($0)")
            }
            XCTAssertTrue(try texts(tab, workbook).contains(CoreDashboard.scanUnreadableText), tab)
        }
    }

    /// A scan file that is not JSON used to fail its sheet as an unexpected error; both tabs say
    /// the scan could not be read, as they do for a file a read refused.
    func testAFailureScanThatIsNotJSONIsSaidOnItsTab() throws {
        for (tab, kind) in [("Patch Failures", "patch-device-failures"),
                            ("Update Failures", "update-device-failures")] {
            let dir = dataDir.appendingPathComponent(kind, isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try Data("not json".utf8)
                .write(to: dir.appendingPathComponent("\(kind)_20261111T120000.json"))
            let workbook = Workbook()
            let dash = CoreDashboard(config: ReportConfig(), dataDir: dataDir, workbook: workbook)
            XCTAssertTrue(try dash.writeFailureTab(tab), tab)
            XCTAssertTrue(try texts(tab, workbook).contains(CoreDashboard.scanUnreadableText), tab)
        }
    }

    /// An update document with neither failure list is a summary, not a scan: its tab does not
    /// read "No update failures found." The same rule the Updates screen's decoder applies.
    func testAnUpdateObjectWithoutTheFailureListsIsNotAScan() throws {
        for document in [["total": 3] as [String: Any], ["unrelated": true], [:]] {
            try snapshot("update-device-failures", document)
            let workbook = Workbook()
            let dash = CoreDashboard(config: ReportConfig(), dataDir: dataDir, workbook: workbook)
            XCTAssertTrue(try dash.writeFailureTab("Update Failures"), "\(document)")
            let found = try texts("Update Failures", workbook)
            XCTAssertTrue(found.contains(CoreDashboard.scanUnreadableText), "\(document)")
            XCTAssertFalse(found.contains("No update failures found."), "\(document)")
        }
        XCTAssertTrue(CoreDashboard.isUpdateScan([["total": 0, "error_devices": NSNull()]]))
        XCTAssertTrue(CoreDashboard.isUpdateScan([["total": 0, "failed_plans": [Any]()]]))
        XCTAssertFalse(CoreDashboard.isUpdateScan([Any]()), "an empty list is no scan either")
    }

    /// The Updates screen's decoder throws on a failure list of the wrong type, so the tab says
    /// the scan could not be read rather than "No update failures found." Each document sits in
    /// a list with a `total`, so it is the list's type that is refused, not a missing `total`.
    func testAnUpdateScanWithAWronglyTypedFailureListIsSaid() throws {
        let lists: [[String: Any]] = [
            ["error_devices": "x"], ["error_devices": [1, 2]], ["failed_plans": ["a": 1]],
            ["error_devices": NSNull(), "failed_plans": "none"],
        ]
        XCTAssertTrue(CoreDashboard.isUpdateScan([["total": 0, "error_devices": [Any]()]]))
        for list in lists {
            let document: [[String: Any]] = [list.merging(["total": 0]) { current, _ in current }]
            XCTAssertFalse(CoreDashboard.isUpdateScan(document), "\(document)")
            try snapshot("update-device-failures", document)
            let workbook = Workbook()
            let dash = CoreDashboard(config: ReportConfig(), dataDir: dataDir, workbook: workbook)
            XCTAssertTrue(try dash.writeFailureTab("Update Failures"), "\(document)")
            let found = try texts("Update Failures", workbook)
            XCTAssertTrue(found.contains(CoreDashboard.scanUnreadableText), "\(document)")
            XCTAssertFalse(found.contains("No update failures found."), "\(document)")
        }
    }

    /// The tab's gate is the Updates screen's own decoder: a document that screen refuses (no
    /// `total`, a row missing a field, an object where a list is) is not "No update failures
    /// found." on the tab either.
    func testAnUpdateScanTheUpdatesDecoderRefusesIsSaidOnItsTab() throws {
        let row: [String: Any] = ["name": "Mac-01"]
        let documents: [Any] = [
            [["error_devices": NSNull(), "failed_plans": NSNull()]],
            [["total": 1, "error_devices": [row], "failed_plans": [Any]()]],
            ["total": 0, "error_devices": [Any](), "failed_plans": [Any]()],
            [["total": -1, "error_devices": [Any](), "failed_plans": [Any]()]],
        ]
        for document in documents {
            try snapshot("update-device-failures", document)
            let workbook = Workbook()
            let dash = CoreDashboard(config: ReportConfig(), dataDir: dataDir, workbook: workbook)
            XCTAssertTrue(try dash.writeFailureTab("Update Failures"), "\(document)")
            let found = try texts("Update Failures", workbook)
            XCTAssertTrue(found.contains(CoreDashboard.scanUnreadableText), "\(document)")
            XCTAssertFalse(found.contains("No update failures found."), "\(document)")
        }
    }

    /// The control for every refusal above: scans in the shape jamf-cli writes are scans, and
    /// neither tab reads them as unreadable (or every scheduled run would exit 7).
    func testScansInTheShapeJamfCLIWritesAreNotUnreadable() throws {
        try snapshot("patch-device-failures", [
            ["policy": "Example Editor", "device": "Mac-01", "error": "no network"],
        ])
        let patch = Workbook()
        let patchDash = CoreDashboard(config: ReportConfig(), dataDir: dataDir, workbook: patch)
        XCTAssertFalse(try patchDash.writeFailureTab("Patch Failures"))
        XCTAssertFalse(
            try texts("Patch Failures", patch).contains(CoreDashboard.scanUnreadableText))

        let device: [String: Any] = [
            "name": "Mac-01", "serial": "S1", "device_type": "Computer", "os_version": "26.1",
            "username": "", "status": "ERROR", "product_key": "k", "updated": "2026-11-11",
        ]
        for lists in [
            ["error_devices": [device], "failed_plans": NSNull()] as [String: Any],
            ["error_devices": NSNull(), "failed_plans": NSNull()],
            ["error_devices": [Any](), "failed_plans": [Any]()],
        ] {
            var envelope = lists
            envelope["total"] = 5
            try snapshot("update-device-failures", [envelope])
            let update = Workbook()
            let updateDash = CoreDashboard(
                config: ReportConfig(), dataDir: dataDir, workbook: update)
            XCTAssertFalse(try updateDash.writeFailureTab("Update Failures"), "\(lists)")
            XCTAssertFalse(
                try texts("Update Failures", update).contains(CoreDashboard.scanUnreadableText),
                "\(lists)")
        }
    }

    /// An alias folder spelling a kind is checked as the primary is: a link there leaves no
    /// scan to trust, whichever alias holds the newer file.
    func testALinkedAliasFolderIsSaidOnTheTab() throws {
        let fm = FileManager.default
        let elsewhere = dataDir.appendingPathComponent("elsewhere", isDirectory: true)
        try fm.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        for (tab, kind) in [("Patch Failures", "patch-device-failures"),
                            ("Update Failures", "update-device-failures")] {
            let alias = kind.replacingOccurrences(of: "-", with: "_")
            let planted = dataDir.appendingPathComponent(alias)
            try fm.createSymbolicLink(at: planted, withDestinationURL: elsewhere)
            defer { try? fm.removeItem(at: planted) }
            let workbook = Workbook()
            let dash = CoreDashboard(config: ReportConfig(), dataDir: dataDir, workbook: workbook)
            XCTAssertTrue(try dash.writeFailureTab(tab), tab)
        }
    }

    /// An empty file, one cut off mid-document and one of spaces hold no list: each is a scan
    /// that cannot be read, on both tabs. So is a list of things that are no failure rows.
    func testAnEmptyOrCutOffScanFileIsSaidOnItsTab() throws {
        for (tab, kind) in [("Patch Failures", "patch-device-failures"),
                            ("Update Failures", "update-device-failures")] {
            let dir = dataDir.appendingPathComponent(kind, isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let file = dir.appendingPathComponent("\(kind)_20261111T120000.json")
            for text in ["", "   \n", #"[{"total": 1, "error_dev"#, "[1, 2]"] {
                try Data(text.utf8).write(to: file)
                let workbook = Workbook()
                let dash = CoreDashboard(
                    config: ReportConfig(), dataDir: dataDir, workbook: workbook)
                XCTAssertTrue(try dash.writeFailureTab(tab), "\(tab): \(text)")
            }
        }
    }

    /// A link or a plain file where a scan folder should be leaves no snapshot to read: the tab
    /// says so, as the Updates and Patch screens do, instead of being left out.
    func testAScanFolderThatIsALinkOrAFileIsSaidOnItsTab() throws {
        let fm = FileManager.default
        let elsewhere = dataDir.appendingPathComponent("elsewhere", isDirectory: true)
        try fm.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        for (tab, kind) in [("Patch Failures", "patch-device-failures"),
                            ("Update Failures", "update-device-failures")] {
            let planted = dataDir.appendingPathComponent(kind)
            for plant in ["file", "link"] {
                if plant == "file" { try Data("x".utf8).write(to: planted) } else {
                    try fm.createSymbolicLink(at: planted, withDestinationURL: elsewhere)
                }
                let workbook = Workbook()
                let dash = CoreDashboard(
                    config: ReportConfig(), dataDir: dataDir, workbook: workbook)
                XCTAssertTrue(try dash.writeFailureTab(tab), "\(tab) with a \(plant)")
                XCTAssertTrue(
                    try texts(tab, workbook).contains(CoreDashboard.scanUnreadableText),
                    "\(tab) with a \(plant) in place of its folder")
                try fm.removeItem(at: planted)
            }
        }
    }

    func testAnUpdateScanOfTheWrongShapeIsSaid() throws {
        try snapshot("update-device-failures", [1, 2])
        let workbook = Workbook()
        let dash = CoreDashboard(config: ReportConfig(), dataDir: dataDir, workbook: workbook)
        XCTAssertTrue(try dash.writeFailureTab("Update Failures"))
        XCTAssertTrue(
            try texts("Update Failures", workbook).contains(CoreDashboard.scanUnreadableText))
    }

    func testAScanOfTheWrongShapeIsSaidAndAnEmptyOneIsNot() throws {
        try snapshot("patch-device-failures", ["policy": "x"])
        let wrong = Workbook()
        let broken = CoreDashboard(config: ReportConfig(), dataDir: dataDir, workbook: wrong)
        XCTAssertTrue(try broken.writeFailureTab("Patch Failures"))
        XCTAssertTrue(
            try texts("Patch Failures", wrong).contains(CoreDashboard.scanUnreadableText))

        try snapshot("patch-device-failures", [Any]())
        let empty = Workbook()
        let fresh = CoreDashboard(config: ReportConfig(), dataDir: dataDir, workbook: empty)
        XCTAssertFalse(try fresh.writeFailureTab("Patch Failures"), "an empty scan is a scan")
        XCTAssertFalse(
            try texts("Patch Failures", empty).contains(CoreDashboard.scanUnreadableText))
    }
}

extension CoreDashboard {
    /// Writes a failure tab ("Patch Failures" or "Update Failures") and says whether its scan was
    /// unreadable: that tab is written with its note and the writer then throws
    /// `UnreadableScanError`, so the registry records the sheet as failed. Any other error is
    /// the caller's.
    func writeFailureTab(_ tab: String) throws -> Bool {
        do {
            if tab == "Patch Failures" {
                try writePatchFailures()
            } else {
                try writeUpdateFailures()
            }
            return false
        } catch is UnreadableScanError {
            return true
        }
    }
}
