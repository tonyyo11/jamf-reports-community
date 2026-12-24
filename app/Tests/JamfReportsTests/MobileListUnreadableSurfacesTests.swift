import Foundation
import XCTest
@testable import JamfReports

/// A mobile list that is on disk and could not be read is said so on the Audit card, in the HTML
/// report's mobile section and on the workbook's mobile sheets, never read as no mobile devices
/// or as no snapshot (`Snapshot.inventoryUnreadable`).
@MainActor
final class MobileListUnreadableSurfacesTests: XCTestCase {
    private let profile = "mobilesurfaces"
    private nonisolated(unsafe) var dataDir: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("JRC-MobileSurfaces-\(UUID().uuidString)", isDirectory: true)
        let workspaces = root.appendingPathComponent("Jamf-Reports", isDirectory: true)
        let workspace = workspaces.appendingPathComponent(profile, isDirectory: true)
        dataDir = workspace.appendingPathComponent("jamf-cli-data", isDirectory: true)
        try FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true)
        try "jamf_cli:\n  data_dir: \"jamf-cli-data\"\n".write(
            to: workspace.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
        setenv("JRC_TEST_WORKSPACES_ROOT", workspaces.path, 1)
        BoundedFile.resetSizeRefusals()
        addTeardownBlock {
            BoundedFile.resetSizeRefusals()
            unsetenv("JRC_TEST_WORKSPACES_ROOT")
            try? FileManager.default.removeItem(at: root)
        }
    }

    private func install(_ kind: String, _ text: String, stamp: String = "20261101T060000") throws {
        let folder = dataDir.appendingPathComponent(kind, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(text.utf8).write(to: folder.appendingPathComponent("\(kind)_\(stamp).json"))
    }

    private func unreadableList() throws { try install(MobileFleetService.deviceKind, "not json") }

    // MARK: Audit card

    func testTheAuditCardSaysAnUnreadableListIsUnreadableNotThatItHasNoFindings() throws {
        try unreadableList()
        let audit = mobileDevicesFindings(profile: profile, staleDays: 30, now: .testNoon)
        XCTAssertTrue(audit.findings.isEmpty)
        XCTAssertTrue(audit.listUnreadable)
    }

    func testNoListAndAReadableEmptyListAreNotUnreadable() throws {
        XCTAssertFalse(mobileDevicesFindings(profile: profile, staleDays: 30, now: .testNoon)
            .listUnreadable, "no mobile device file: nothing to be unreadable")
        try install(MobileFleetService.deviceKind, "[]")
        XCTAssertFalse(mobileDevicesFindings(profile: profile, staleDays: 30, now: .testNoon)
            .listUnreadable, "a list read as empty is a tenant with no mobile devices")
    }

    func testTheUnreadableCardTextIsOneSentenceThatNamesTheList() {
        let text = MobileDevicesSection.unreadableText
        XCTAssertTrue(text.contains("mobile device list could not be read"), text)
    }

    func testScopingKeepsTheUnreadableFlagOfARowSetStandingInForAnOlderFile() {
        var snapshot = MobileFleetService.Snapshot(
            isDetected: true, lightDevices: [],
            richDevices: [MobileDeviceInventoryItem(mobileDeviceId: "1", deviceType: "iOS")],
            profiles: [], sourceFile: nil, snapshotDate: nil)
        snapshot.inventoryUnreadable = true
        XCTAssertTrue(snapshot.scoped(by: FleetScope(excludesUnmanaged: true)).snapshot
            .inventoryUnreadable)
    }

    // MARK: HTML report

    func testTheHTMLSectionSaysTheListCouldNotBeRead() throws {
        try unreadableList()
        let report = HtmlReport(config: try ConfigLoader.loadFromString(""), dataDir: dataDir)
        let block = report.buildMobileFleet(report.loadInputs(for: [.mobileFleet]).mobile)
        XCTAssertEqual(block.omission, "the mobile device list could not be read")
    }

    // MARK: The report's "Left out of this report" list

    /// A template with the mobile section and no catalog counts, which would name the profiles
    /// file on their own.
    private func wholeReport() async throws -> String {
        let out = dataDir.deletingLastPathComponent().appendingPathComponent("report.html")
        try await ReportEngine.generateHTML(
            config: ReportConfig(), dataDir: dataDir, outputURL: out,
            workspace: try WorkspaceID(validating: profile), template: ComplianceTemplate(),
            locateJamfCLI: { nil }, onLine: { _ in })
        return try String(contentsOf: out, encoding: .utf8)
    }

    /// A newest mobile file the report could not read is named in its list of what it left out,
    /// whether it is a link, a file that may not be opened or one that is no list of rows.
    func testAMobileFileTheReportCouldNotReadIsNamedAsLeftOut() async throws {
        let named = [MobileFleetService.deviceKind, "classic-ios-profiles"]
        for unread in ["link", "denied", "damaged"] {
            // The older inventory snapshot is rows only, read by another path: only a link is
            // asked of it here.
            let kinds = unread == "link"
                ? named + [MobileFleetService.legacyInventoryKind] : named
            try? FileManager.default.removeItem(at: dataDir)
            for kind in kinds {
                try install(kind, "[]")
                let folder = dataDir.appendingPathComponent(kind, isDirectory: true)
                let newest = folder.appendingPathComponent("\(kind)_20261102T060000.json")
                if unread == "link" {
                    try FileManager.default.createSymbolicLink(
                        at: newest, withDestinationURL: folder.appendingPathComponent(
                            "\(kind)_20261101T060000.json"))
                } else {
                    try install(kind, unread == "damaged" ? "{" : "[]", stamp: "20261102T060000")
                }
                if unread == "denied" {
                    try FileManager.default.setAttributes(
                        [.posixPermissions: 0o000], ofItemAtPath: newest.path)
                }
            }
            let report = try await wholeReport()
            for kind in kinds {
                XCTAssertTrue(report.contains("\(kind) data — "), "\(unread): \(kind)")
            }
        }
    }

    /// The pick drops a link that leaves its folder, so the report has to ask for one by name,
    /// whichever file the device rows come from.
    func testANewestLinkOutOfItsFolderIsNamedAsLeftOut() async throws {
        let list = MobileFleetService.deviceKind
        let legacy = MobileFleetService.legacyInventoryKind
        let rows = #"[{"general": {"udid": "u1", "displayName": "Pad", "managed": true}}]"#
        for (planted, supplier) in [([list, "classic-ios-profiles"], legacy), ([legacy], list)] {
            try? FileManager.default.removeItem(at: dataDir)
            BoundedFile.resetSizeRefusals()
            try install(supplier, rows, stamp: "20261103T060000")
            for kind in planted {
                try install(kind, "[]")
                let outside = dataDir.appendingPathComponent("outside-\(kind).json")
                try Data("[]".utf8).write(to: outside)
                try FileManager.default.createSymbolicLink(
                    at: dataDir.appendingPathComponent("\(kind)/\(kind)_20261102T060000.json"),
                    withDestinationURL: outside)
            }
            let report = try await wholeReport()
            for kind in planted {
                XCTAssertTrue(report.contains("\(kind) data — "), "rows from \(supplier): \(kind)")
            }
        }
    }

    // MARK: Workbook

    private func dashboard(_ lines: LineBox = LineBox()) -> CoreDashboard {
        CoreDashboard(
            config: ReportConfig(), dataDir: dataDir, workbook: Workbook(),
            onLine: { lines.append($0.text) })
    }

    private final class LineBox: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [String] = []
        func append(_ line: String) { lock.lock(); stored.append(line); lock.unlock() }
        var lines: [String] { lock.lock(); defer { lock.unlock() }; return stored }
    }

    func testEachMobileSheetSaysTheListCouldNotBeReadInsteadOfNoSnapshot() throws {
        try unreadableList()
        let lines = LineBox()
        let dash = dashboard(lines)
        let writers: [(String, () throws -> Void)] = [
            ("Mobile Inventory", dash.writeMobileInventory),
            ("Mobile Supervision Status", dash.writeMobileSupervisionStatus),
            ("Mobile Fleet Summary", dash.writeMobileFleetSummary),
        ]
        for (sheet, write) in writers {
            XCTAssertThrowsError(try write(), sheet) { error in
                XCTAssertEqual((error as? CoreDashboardError)?.skipReason,
                               "The mobile device list could not be read", sheet)
            }
            XCTAssertTrue(lines.lines.contains {
                $0.contains("[warn]") && $0.contains(sheet) && $0.contains("could not be read")
            }, "\(sheet): \(lines.lines)")
        }
    }

    /// One id of another type, and neither mobile reader takes the list: no sheet is written
    /// from it, so no row with a blank name or serial number.
    func testNoMobileSheetIsWrittenFromAListWithAMistypedID() throws {
        let typed = #"[{"id":1,"name":"A","serialNumber":"S1","deviceType":"iOS"},"#
            + #"{"id":"2","name":"B","serialNumber":"S2","deviceType":"iOS"}]"#
        let flat = typed.replacingOccurrences(of: "deviceType", with: "type")
        for text in [typed, flat] {
            try install(MobileFleetService.deviceKind, text)
            let lines = LineBox()
            let dash = dashboard(lines)
            let writers: [(String, () throws -> Void)] = [
                ("Mobile Inventory", dash.writeMobileInventory),
                ("Mobile Supervision Status", dash.writeMobileSupervisionStatus),
                ("Mobile Fleet Summary", dash.writeMobileFleetSummary),
            ]
            for (sheet, write) in writers {
                XCTAssertThrowsError(try write(), "\(sheet): \(text)") { error in
                    XCTAssertEqual((error as? CoreDashboardError)?.skipReason,
                                   "The mobile device list could not be read", sheet)
                }
                XCTAssertNil(dash.workbook.sheet(named: sheet), "rows were written: \(text)")
                XCTAssertTrue(lines.lines.contains {
                    $0.contains("[warn]") && $0.contains(sheet) && $0.contains("could not be read")
                }, "\(sheet): \(lines.lines)")
            }
        }
    }

    func testAReadableEmptyListIsNotUnreadableAndLogsNoWarning() throws {
        try install(MobileFleetService.deviceKind, "[]")
        let lines = LineBox()
        XCTAssertThrowsError(try dashboard(lines).writeMobileInventory()) { error in
            XCTAssertFalse(
                (error as? CoreDashboardError)?.skipReason.contains("could not be read") == true,
                "\(error)")
        }
        XCTAssertEqual(lines.lines.filter { $0.contains("[warn]") }, [])
    }

    /// A list over the size limit keeps the message that names its size.
    func testAnOversizeListKeepsTheMessageThatNamesItsSize() throws {
        let folder = dataDir.appendingPathComponent(MobileFleetService.deviceKind)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent(
            "\(MobileFleetService.deviceKind)_20261101T060000.json")
        try Data(count: 3 * 1_048_576).write(to: file)
        BoundedFile.resetSizeRefusals()
        addTeardownBlock { BoundedFile.resetSizeRefusals() }
        XCTAssertNil(BoundedFile.readSnapshotLogged(file, limit: 2 * 1_048_576))
        XCTAssertThrowsError(try dashboard().writeMobileInventory()) { error in
            XCTAssertEqual(
                (error as? CoreDashboardError)?.skipReason,
                "the mobile-devices-list snapshot is 3 MB, over the 2 MB this Mac reads; left out")
        }
    }

    /// OS Currency's mobile rows show a dash for a list that could not be read, not 0 and 0.
    func testOSCurrencyShowsDashesForAMobileListThatCouldNotBeRead() throws {
        let sofa = dataDir.appendingPathComponent("sofa", isDirectory: true)
        try FileManager.default.createDirectory(at: sofa, withIntermediateDirectories: true)
        try TestFixtures.copyFile(
            TestFixtures.dir("sofa/ios_data_feed.json"),
            to: sofa.appendingPathComponent("ios_data_feed.json"))
        func isDash(_ cell: CellValue?) -> Bool {
            if case .string("\u{2014}")? = cell { return true }
            return false
        }
        func iosRow(_ dash: CoreDashboard) throws -> [CellValue?] {
            try dash.writeOSCurrency()
            let cells = try XCTUnwrap(dash.workbook.sheet(named: "OS Currency")).dedupedCells
            let row = try XCTUnwrap(cells.first {
                if case .string(let text) = $0.value { return $0.col == 0 && text.contains("iOS") }
                return false
            }?.row)
            return (7...9).map { col in cells.first { $0.row == row && $0.col == col }?.value }
        }
        let none = try iosRow(dashboard())
        if case .int(0)? = none[0] {} else { XCTFail("no list at all counts 0 on latest: \(none)") }
        try unreadableList()
        let lines = LineBox()
        let unreadable = try iosRow(dashboard(lines))
        XCTAssertTrue(unreadable.allSatisfy(isDash), "\(unreadable)")
        XCTAssertTrue(lines.lines.contains {
            $0.contains("[warn]") && $0.contains("OS Currency") && $0.contains("could not be read")
        }, "\(lines.lines)")
    }

    func testNoMobileFileStillSaysNoCachedSnapshot() throws {
        XCTAssertThrowsError(try dashboard().writeMobileInventory()) { error in
            XCTAssertTrue(
                (error as? CoreDashboardError)?.skipReason.hasPrefix("No cached") == true,
                "\(error)")
        }
    }

    func testTheFleetSummaryKeepsItsProfilesAndStatesTheUnreadableListInTheDeviceRows() throws {
        try unreadableList()
        try install("classic-ios-profiles", #"[{"id":"1","name":"Wi-Fi"}]"#)
        let dash = dashboard()
        try dash.writeMobileFleetSummary()
        let sheet = try XCTUnwrap(dash.workbook.sheet(named: "Mobile Fleet Summary"))
        let cells = sheet.dedupedCells
        func value(_ label: String) -> String? {
            guard let row = cells.first(where: {
                $0.col == 0 && "\($0.value)".contains(label)
            })?.row else { return nil }
            return cells.first { $0.row == row && $0.col == 1 }.map { "\($0.value)" }
        }
        XCTAssertTrue(value("Mobile Device List")?.contains("could not be read") == true,
                      "\(cells.map { "\($0.row),\($0.col)=\($0.value)" })")
        XCTAssertNil(value("Inventory Rows Returned"), "no zero count stands in for the rows")
    }
}
