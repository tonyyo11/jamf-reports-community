import Foundation
import XCTest
@testable import JamfReports

/// Custom EA tabs and the EA Warnings tab, written from the `ea-results` and
/// `computer-extension-attributes` snapshots instead of a CSV.
final class EASheetsTests: XCTestCase {

    private var dataDir: URL!
    private var saved: String?

    override func setUpWithError() throws {
        dataDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-easheets-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true)
        // generate writes beside the workbook; keep that out of a real workspace.
        saved = ProcessInfo.processInfo.environment["JRC_TEST_WORKSPACES_ROOT"]
        setenv("JRC_TEST_WORKSPACES_ROOT", dataDir.path, 1)
    }

    override func tearDownWithError() throws {
        if let saved { setenv("JRC_TEST_WORKSPACES_ROOT", saved, 1) }
        else { unsetenv("JRC_TEST_WORKSPACES_ROOT") }
        try? FileManager.default.removeItem(at: dataDir)
    }

    // MARK: - Helpers

    private func snapshot(_ kind: String, _ json: Any) throws {
        let dir = dataDir.appendingPathComponent(kind, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: json)
            .write(to: dir.appendingPathComponent("\(kind)_20261004T100000.json"))
    }

    private func results(_ rows: [(device: String, ea: String, value: String)]) throws {
        try snapshot("ea-results", rows.map {
            ["definition_id": "1", "device": $0.device, "ea_name": $0.ea, "value": $0.value]
        })
    }

    private func write(_ eas: [CustomEAConfig]) throws -> (Workbook, [String]) {
        var config = ReportConfig()
        config.customEas = eas
        let workbook = Workbook()
        let sheets = try XCTUnwrap(EASheets.load(
            config: config, workbook: workbook, dataDir: dataDir))
        return (workbook, sheets.writeAll(sheets: SheetsConfig()))
    }

    /// Cell text by row then column; numbers as text.
    private func grid(_ workbook: Workbook, _ tab: String) throws -> [[Int: String]] {
        let sheet = try XCTUnwrap(workbook.sheet(named: tab), "no tab \(tab)")
        var rows: [Int: [Int: String]] = [:]
        for cell in sheet.dedupedCells {
            switch cell.value {
            case .string(let text): rows[cell.row, default: [:]][cell.col] = text
            case .int(let number): rows[cell.row, default: [:]][cell.col] = String(number)
            case .double(let number): rows[cell.row, default: [:]][cell.col] = "\(number)"
            default: break
            }
        }
        return rows.sorted { $0.key < $1.key }.map(\.value)
    }

    private func row(_ grid: [[Int: String]], _ first: String) throws -> [Int: String] {
        try XCTUnwrap(grid.first { $0[0] == first }, "no row \(first) in \(grid)")
    }

    // MARK: - The five types

    func testBooleanTabCountsTrueOtherAndBlank() throws {
        try results([("A", "FV", "Encrypted"), ("B", "FV", "Encrypted"),
                     ("C", "FV", "Not Encrypted"), ("D", "FV", "  ")])
        let (wb, written) = try write([
            CustomEAConfig(name: "FileVault", column: "FV", type: .boolean, trueValue: "encrypted"),
        ])
        XCTAssertEqual(written, ["FileVault"])
        let grid = try grid(wb, "FileVault")
        XCTAssertEqual(try row(grid, "encrypted (pass)")[1], "2",
                       "true_value is matched ignoring case")
        XCTAssertEqual(try row(grid, "Other")[1], "1")
        XCTAssertEqual(try row(grid, "Unknown/Blank")[1], "1")
    }

    func testBooleanTabMatchesBothTurkishFormsOfI() throws {
        try results([("A", "Disk", "Açık"), ("B", "Disk", "AÇIK"), ("C", "Disk", "kapalı")])
        let (wb, _) = try write([
            CustomEAConfig(name: "Disk", column: "Disk", type: .boolean, trueValue: "açık"),
        ])
        XCTAssertEqual(try row(try grid(wb, "Disk"), "açık (pass)")[1], "2")

        try results([("a", "Agent", "aktif"), ("b", "Agent", "AKT\u{130}F")])
        let (dotted, _) = try write([
            CustomEAConfig(name: "Agent", column: "Agent", type: .boolean, trueValue: "AKT\u{130}F"),
        ])
        XCTAssertEqual(try row(try grid(dotted, "Agent"), "AKT\u{130}F (pass)")[1], "2")
    }

    /// A space quoted before or after a value in config.yaml is not part of it: the tab counted
    /// no Mac for it while the period report, which trims, counted them.
    func testASpaceAroundAConfiguredValueIsNotPartOfIt() throws {
        let config = try ConfigLoader.loadFromString("""
            custom_eas:
              - name: Disk
                column: Disk
                type: boolean
                true_value: " Encrypted "
              - name: OS
                column: OS
                type: version
                current_versions: [" 26", "15.7 ", "  "]
            """)
        try results([("A", "Disk", "Encrypted"), ("B", "Disk", "No"),
                     ("A", "OS", "26.1"), ("B", "OS", "15.7.2"), ("C", "OS", "14.8")])
        let (wb, _) = try write(try XCTUnwrap(config.customEas))
        XCTAssertEqual(try row(try grid(wb, "Disk"), "Encrypted (pass)")[1], "1")
        let versions = try grid(wb, "OS")
        XCTAssertEqual(try row(versions, "26.1")[2], "Current")
        XCTAssertEqual(try row(versions, "15.7.2")[2], "Current")
        XCTAssertEqual(try row(versions, "14.8")[2], "Outdated")
    }

    /// A blank is no value: the share is of the Macs that reported one, and with none there
    /// is no share at all.
    func testBooleanPercentLeavesBlanksOutOfTheShare() throws {
        try results([("A", "Token", "0"), ("B", "Token", "0"), ("C", "Token", "0"),
                     ("D", "Token", "")])
        let (wb, _) = try write([
            CustomEAConfig(name: "Token", column: "Token", type: .boolean, trueValue: "0"),
        ])
        let pass = try row(try grid(wb, "Token"), "0 (pass)")
        XCTAssertEqual(pass[1], "3")
        XCTAssertEqual(pass[2], "1.0", "3 of 3 reporting, not 3 of 4")

        try results([("A", "Token", ""), ("B", "Token", " ")])
        let (empty, _) = try write([
            CustomEAConfig(name: "Token", column: "Token", type: .boolean, trueValue: "0"),
        ])
        XCTAssertNil(try row(try grid(empty, "Token"), "0 (pass)")[2])
    }

    func testPercentageTabGivesABlankAndANonNumberNoStatus() throws {
        try results([("A", "Disk", ""), ("B", "Disk", "87"), ("C", "Disk", "N/A"),
                     ("D", "Disk", "96%"), ("E", "Disk", "12")])
        let (wb, _) = try write([
            CustomEAConfig(name: "Disk", column: "Disk", type: .percentage,
                           warningThreshold: 80, criticalThreshold: 90),
        ])
        let grid = try grid(wb, "Disk")
        let values = grid.compactMap { $0[0] }.drop { $0 != "Value" }.dropFirst()
        XCTAssertEqual(Array(values), ["12", "87", "96%", "N/A", "Unknown/Blank"])
        XCTAssertEqual(try row(grid, "12")[2], "OK")
        XCTAssertEqual(try row(grid, "96%")[2], "Critical")
        XCTAssertNil(try row(grid, "N/A")[2], "not a number, so not OK")
        XCTAssertEqual(try row(grid, "Unknown/Blank")[1], "1")
        XCTAssertNil(try row(grid, "Unknown/Blank")[2])
        XCTAssertNil(grid.first { $0[0] == "" }, "no row for the blank value itself")
    }

    func testVersionTabCountsABlankApartWithNoStatus() throws {
        try results([("A", "OS", "26.1"), ("B", "OS", "")])
        let (wb, _) = try write([
            CustomEAConfig(name: "OS", column: "OS", type: .version, currentVersions: ["26"]),
        ])
        let grid = try grid(wb, "OS")
        XCTAssertEqual(try row(grid, "Unknown/Blank")[1], "1")
        XCTAssertNil(try row(grid, "Unknown/Blank")[2], "not Outdated")
        XCTAssertNil(grid.first { $0[0] == "" })
    }

    func testPercentageTabGradesAgainstTheThresholds() throws {
        try results([("A", "Disk", "95"), ("B", "Disk", "85"), ("C", "Disk", "50")])
        let (wb, _) = try write([
            CustomEAConfig(name: "Disk", column: "Disk", type: .percentage,
                           warningThreshold: 80, criticalThreshold: 90),
        ])
        let grid = try grid(wb, "Disk")
        XCTAssertEqual(try row(grid, "95")[2], "Critical")
        XCTAssertEqual(try row(grid, "85")[2], "Warning")
        XCTAssertEqual(try row(grid, "50")[2], "OK")
    }

    func testVersionTabOrdersASuffixedPatchAndAPreReleaseLikeTheInstaller() throws {
        try results([("A", "OS", "15.7.2"), ("B", "OS", "15.7.3b"), ("C", "OS", "15.8-rc1"),
                     ("D", "OS", "15.8")])
        let (wb, _) = try write([CustomEAConfig(name: "OS", column: "OS", type: .version)])
        let grid = try grid(wb, "OS")
        let versions = grid.compactMap { $0[0] }.filter { $0.first?.isNumber == true }
        XCTAssertEqual(versions, ["15.8", "15.8-rc1", "15.7.3b", "15.7.2"])
    }

    func testVersionTabMarksCurrentAndSortsNewestFirst() throws {
        try results([("A", "OS", "15.7"), ("B", "OS", "26.1"), ("C", "OS", "26.1")])
        let (wb, _) = try write([
            CustomEAConfig(name: "OS", column: "OS", type: .version, currentVersions: ["26"]),
        ])
        let grid = try grid(wb, "OS")
        let versions = grid.compactMap { $0[0] }.filter { $0.first?.isNumber == true }
        XCTAssertEqual(versions, ["26.1", "15.7"])
        XCTAssertEqual(try row(grid, "26.1")[1], "2")
        XCTAssertEqual(try row(grid, "26.1")[2], "Current")
        XCTAssertEqual(try row(grid, "15.7")[2], "Outdated")
    }

    func testTextTabCountsValuesAndKeepsAMultiLineValueWhole() throws {
        let multi = "line one\nline two"
        try results([("A", "Notes", multi), ("B", "Notes", multi), ("C", "Notes", "plain"),
                     ("D", "Notes", "plain"), ("E", "Notes", "plain"), ("F", "Notes", "")])
        let (wb, _) = try write([CustomEAConfig(name: "Notes", column: "Notes", type: .text)])
        let grid = try grid(wb, "Notes")
        XCTAssertEqual(try row(grid, "plain")[1], "3")
        XCTAssertEqual(try row(grid, multi)[1], "2", "one row, not split at the newline")
        XCTAssertEqual(try row(grid, "(blank)")[1], "1")
    }

    func testDateTabFillsSerialsFromAUniqueNameAndLeavesAnAmbiguousOneBlank() throws {
        try results([("Mac-1", "Cert", "2000-01-01 00:00:00"),
                     ("Mac-2", "Cert", "2999-01-01 00:00:00"),
                     ("Twin", "Cert", "2999-01-01 00:00:00")])
        try snapshot("computers", [
            ["id": 1, "general": ["name": "Mac-1"], "hardware": ["serialNumber": "SER1"]],
            ["id": 2, "general": ["name": "mac-2 "], "hardware": ["serialNumber": "SER2"]],
            ["id": 3, "general": ["name": "Twin"], "hardware": ["serialNumber": "SER3"]],
            ["id": 4, "general": ["name": "Twin"], "hardware": ["serialNumber": "SER4"]],
        ])
        let (wb, _) = try write([CustomEAConfig(name: "Cert", column: "Cert", type: .date)])
        let grid = try grid(wb, "Cert")
        XCTAssertEqual(try row(grid, "Mac-1")[1], "SER1")
        XCTAssertEqual(try row(grid, "Mac-1")[4], "Expired")
        XCTAssertEqual(try row(grid, "Mac-2")[1], "SER2", "names join ignoring case and padding")
        XCTAssertEqual(try row(grid, "Mac-2")[4], "OK")
        XCTAssertEqual(try row(grid, "Twin")[1] ?? "", "",
                       "two Macs share the name, so no serial is guessed")
    }

    // MARK: - Date status

    /// Status and Days Until for a date `offset` seconds from now, with the given warning window.
    private func dateStatus(offset: TimeInterval, warnDays: Int = 30) throws -> (String, String) {
        let stamp = ISO8601DateFormatter().string(from: Date().addingTimeInterval(offset))
        try results([("Mac-1", "Cert", stamp)])
        let (wb, _) = try write([
            CustomEAConfig(name: "Cert", column: "Cert", type: .date, warningDays: warnDays),
        ])
        let found = try row(try grid(wb, "Cert"), "Mac-1")
        return (try XCTUnwrap(found[4]), try XCTUnwrap(found[3]))
    }

    func testDateExpiredAnHourAgoIsExpiredNotExpiringToday() throws {
        let (status, days) = try dateStatus(offset: -3600)
        XCTAssertEqual(status, "Expired")
        // The writer tab-prefixes a leading "-" so a spreadsheet never reads it as a formula.
        XCTAssertEqual(days.trimmingCharacters(in: .whitespaces), "-1")
    }

    func testDateExpiringInAnHourIsExpiringToday() throws {
        let (status, days) = try dateStatus(offset: 3600)
        XCTAssertEqual(status, "Expiring (0d)")
        XCTAssertEqual(days, "0")
    }

    func testDateWindowBoundaryIsInclusiveOfTheWarningDays() throws {
        let day: TimeInterval = 86400
        XCTAssertEqual(try dateStatus(offset: 30 * day + 3600).0, "Expiring (30d)")
        XCTAssertEqual(try dateStatus(offset: 31 * day + 3600).0, "OK")
    }

    func testDateInTheMiddleOfTheWindowShowsWholeDaysRemaining() throws {
        let (status, days) = try dateStatus(offset: 10 * 86400 + 12 * 3600)
        XCTAssertEqual(status, "Expiring (10d)")
        XCTAssertEqual(days, "10")
    }

    // MARK: - Two-digit years

    private final class Lines: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [String] = []
        func add(_ line: CLIBridge.LogLine) { lock.lock(); items.append(line.text); lock.unlock() }
        var all: [String] { lock.lock(); defer { lock.unlock() }; return items }
    }

    func testADateWithATwoDigitYearStaysAsTypedWithNoDaysOrStatus() throws {
        try results([("Mac-1", "Cert", "13/01/26"), ("Mac-2", "Cert", "01/02/26"),
                     ("Mac-3", "Cert", "13/01/2099"), ("Mac-4", "Cert", "2099-01-13"),
                     ("Mac-5", "Cert", "01/13/2099")])
        var config = ReportConfig()
        config.customEas = [CustomEAConfig(name: "Cert", column: "Cert", type: .date)]
        let lines = Lines()
        let workbook = Workbook()
        let sheets = try XCTUnwrap(EASheets.load(
            config: config, workbook: workbook, dataDir: dataDir, onLine: lines.add))
        _ = sheets.writeAll(sheets: SheetsConfig())
        let cells = try grid(workbook, "Cert")
        for (mac, typed) in [("Mac-1", "13/01/26"), ("Mac-2", "01/02/26")] {
            let found = try row(cells, mac)
            XCTAssertEqual(found[2], typed)
            XCTAssertEqual(found[3] ?? "", "", "no Days Until for \(typed)")
            XCTAssertEqual(found[4] ?? "", "", "no Status for \(typed)")
        }
        XCTAssertEqual(try row(cells, "Mac-3")[4], "Unknown", "a day-first date is unread as before")
        XCTAssertEqual(try row(cells, "Mac-4")[4], "OK")
        XCTAssertEqual(try row(cells, "Mac-5")[4], "OK")
        XCTAssertEqual(lines.all.count, 2, "\(lines.all)")
        XCTAssertEqual(
            lines.all.first, "[warn] 2 dates in 'Cert' have a two-digit year and were not read")
        XCTAssertTrue(
            lines.all.last?.hasPrefix("[warn] date field 'Cert' has 1 value") == true,
            "13/01/2099 is the one day-first value: \(lines.all)")
    }

    func testOneTwoDigitYearIsNamedInTheSingularAndFourDigitsSayNothing() throws {
        /// Every line the load logged, so a second warning for one value fails.
        func warns(_ value: String, field: String = "Cert") throws -> [String] {
            var config = ReportConfig()
            config.customEas = [CustomEAConfig(name: field, column: field, type: .date)]
            try results([("Mac-1", field, value)])
            let lines = Lines()
            _ = EASheets.load(
                config: config, workbook: Workbook(), dataDir: dataDir, onLine: lines.add)
            return lines.all
        }
        XCTAssertEqual(
            try warns("1/2/26"), ["[warn] 1 date in 'Cert' has a two-digit year and was not read"])
        XCTAssertEqual(try warns("2099-01-13T10:00:00Z"), [])
        XCTAssertEqual(try warns("01/13/2099"), [])
        XCTAssertEqual(try warns("13/01/26").count, 1, "no day-first line beside it")
        let hostile = try warns("13/01/26", field: "Cert\n[partial] x")
        XCTAssertEqual(hostile.count, 1)
        XCTAssertFalse(hostile.first?.contains("\n") ?? true, "a name cannot start a log line")
    }

    // MARK: - Matching

    func testEANameMatchesIgnoringCaseAndPadding() throws {
        try results([("A", "FileVault Status", "Encrypted")])
        let (_, written) = try write([
            CustomEAConfig(name: "FV", column: "  FILEVAULT status ", type: .text),
        ])
        XCTAssertEqual(written, ["FV"])
    }

    // MARK: - EA Warnings

    func testWarningsNameAnUndefinedAndAnEmptyEA() throws {
        try results([("A", "Present", "x")])
        try snapshot("computer-extension-attributes", [
            ["id": "1", "name": "Present", "dataType": "STRING", "enabled": true],
            ["id": "2", "name": "Empty One", "dataType": "STRING", "enabled": true],
        ])
        let (wb, written) = try write([
            CustomEAConfig(name: "Has Rows", column: "present", type: .text),
            CustomEAConfig(name: "Empty", column: "empty one", type: .text),
            CustomEAConfig(name: "Typo", column: "Presnt", type: .text),
            CustomEAConfig(name: "Blank", column: " ", type: .text),
        ])
        XCTAssertEqual(written, ["Has Rows", "EA Warnings"])
        let grid = try grid(wb, "EA Warnings")
        XCTAssertEqual(try row(grid, "Empty")[2], "Defined in Jamf Pro, no values collected")
        XCTAssertEqual(try row(grid, "Typo")[2], "Not defined in Jamf Pro")
        XCTAssertEqual(try row(grid, "Blank")[2], "No column configured")
    }

    func testNoWarningsTabWhenEveryEAHasRows() throws {
        try results([("A", "One", "x")])
        let (_, written) = try write([CustomEAConfig(name: "One", column: "One", type: .text)])
        XCTAssertEqual(written, ["One"])
    }

    // MARK: - Which source speaks

    func testNothingCollectedMeansNoTabs() throws {
        var config = ReportConfig()
        config.customEas = [CustomEAConfig(name: "One", column: "One", type: .text)]
        XCTAssertNil(EASheets.load(config: config, workbook: Workbook(), dataDir: dataDir),
                     "with no EA data at all there is nothing to say")
    }

    func testDefinitionsAloneWarn() throws {
        try snapshot("computer-extension-attributes", [["id": "1", "name": "One"]])
        let (_, written) = try write([CustomEAConfig(name: "One", column: "One", type: .text)])
        XCTAssertEqual(written, ["EA Warnings"])
    }

    // MARK: - Unreadable snapshots

    private func rawSnapshot(_ kind: String, _ text: String) throws {
        let dir = dataDir.appendingPathComponent(kind, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data(text.utf8).write(to: dir.appendingPathComponent("\(kind)_20261004T100000.json"))
    }

    private func writeLogged(_ eas: [CustomEAConfig]) throws -> (Workbook, [String], [String]) {
        var config = ReportConfig()
        config.customEas = eas
        let workbook = Workbook()
        let lines = LineBox()
        let sheets = try XCTUnwrap(EASheets.load(
            config: config, workbook: workbook, dataDir: dataDir, onLine: lines.append),
            "an unreadable snapshot must not drop the EA tabs without a word")
        return (workbook, sheets.writeAll(sheets: SheetsConfig()), lines.texts)
    }

    /// A kind folder that is a plain file or a link is a snapshot the app refused, not one never
    /// collected: the tabs say so and the log names the kind.
    func testAKindFolderThatIsAPlainFileWarnsInsteadOfReadingAsNeverCollected() throws {
        try Data("x".utf8).write(to: dataDir.appendingPathComponent("ea-results"))
        let (wb, written, log) = try writeLogged([
            CustomEAConfig(name: "One", column: "One", type: .text),
        ])
        XCTAssertEqual(written, ["EA Warnings"])
        XCTAssertEqual(log.filter { $0.hasPrefix("[warn] ea-results") }.count, 1, "\(log)")
        let reason = try XCTUnwrap(try row(try grid(wb, "EA Warnings"), "One")[2])
        XCTAssertTrue(reason.hasPrefix("snapshot unreadable: ea-results"), reason)
    }

    func testUnreadableResultsWarnsAndNamesTheReasonPerEA() throws {
        try rawSnapshot("ea-results", "this is not json")
        let (wb, written, log) = try writeLogged([
            CustomEAConfig(name: "One", column: "One", type: .text),
        ])
        XCTAssertEqual(written, ["EA Warnings"])
        XCTAssertEqual(log.filter { $0.hasPrefix("[warn] ea-results") }.count, 1, "\(log)")
        let reason = try XCTUnwrap(try row(try grid(wb, "EA Warnings"), "One")[2])
        XCTAssertTrue(reason.hasPrefix("snapshot unreadable: ea-results"), reason)
    }

    func testAnUnreadableSnapshotNeedsAttentionAndAReadableOneClearsIt() throws {
        func changes() throws -> [AttentionCode: AttentionChange] {
            let log = AttentionLog(profile: "p", usesAppRecord: false)
            try AttentionLog.$current.withValue(log) {
                _ = try writeLogged([CustomEAConfig(name: "One", column: "One", type: .text)])
            }
            return log.changes
        }
        try rawSnapshot("ea-results", "this is not json")
        XCTAssertEqual(try changes(),
                       [.eaSnapshotUnreadable: .raised("ea-results snapshot unreadable")])
        try results([(device: "Mac-1", ea: "One", value: "x")])
        XCTAssertEqual(try changes(), [.eaSnapshotUnreadable: .cleared])
    }

    /// One unreadable file is one Needs attention item. Where the EA tabs raised theirs, neither
    /// general item ("not read", "too large to read") lists the file again; another kind, or a
    /// run without custom EAs, still gets the general item, and the run log keeps every warning.
    func testOneUnreadableFileRaisesOneItem() throws {
        defer { BoundedFile.resetSizeRefusals() }
        func changes(eas: Bool, alsoRefused: String? = nil) -> [AttentionCode: AttentionChange] {
            BoundedFile.resetSizeRefusals()
            var config = ReportConfig()
            config.customEas = eas ? [CustomEAConfig(name: "One", column: "One", type: .text)] : []
            let log = AttentionLog(profile: "p", usesAppRecord: false)
            let lines = LineBox()
            AttentionLog.$current.withValue(log) {
                // The Extension Attributes tab and the compliance rows read the files too, and
                // record one that does not decode.
                for kind in ["ea-results", "computer-extension-attributes"] {
                    let data = try? ReportEngine.loadLatestSnapshotData(
                        kind: kind, dataDir: dataDir)
                    if data == Data("not json".utf8) {
                        BoundedFile.noteOtherRefusal(kind: kind, reason: "damaged")
                    }
                }
                if let alsoRefused {
                    BoundedFile.noteOtherRefusal(kind: alsoRefused, reason: "damaged")
                }
                _ = EASheets.load(config: config, workbook: Workbook(), dataDir: dataDir)
                ReportEngine.reportSizeRefusals(artifact: "tabs", onLine: lines.append)
            }
            XCTAssertEqual(lines.texts.count, alsoRefused == nil ? 1 : 2, "\(lines.texts)")
            return log.changes
        }
        for kind in ["ea-results", "computer-extension-attributes"] {
            let folder = dataDir.appendingPathComponent(kind)
            let file = folder.appendingPathComponent("\(kind)_20261004T100000.json")
            let own = AttentionChange.raised("\(kind) snapshot unreadable")
            for (way, code) in [("damaged", AttentionCode.snapshotNotRead),
                                ("a folder", .snapshotNotRead), ("too large", .snapshotTooLarge)] {
                try rawSnapshot(kind, "not json")
                if way == "a folder" {
                    try FileManager.default.removeItem(at: file)
                    try FileManager.default.createDirectory(
                        at: file, withIntermediateDirectories: false)
                } else if way == "too large" {
                    let handle = try FileHandle(forWritingTo: file)
                    try handle.truncate(atOffset: UInt64(BoundedFile.limit(forKind: kind) + 1))
                    try handle.close()
                }
                let what = "\(kind), \(way)"
                // Nothing was open, so the general items record no change at all.
                XCTAssertEqual(changes(eas: true), [.eaSnapshotUnreadable: own], what)
                XCTAssertEqual(
                    changes(eas: true, alsoRefused: "policy-status")[.snapshotNotRead],
                    .raised("Not read, so left out of reports: policy-status. "
                        + "See the run log for why."), what)
                let general = changes(eas: false)
                XCTAssertEqual(general[.eaSnapshotUnreadable], .cleared, what)
                guard case .raised(let text)? = general[code], text.contains(kind) else {
                    XCTFail("\(what): \(general)")
                    continue
                }
                try FileManager.default.removeItem(at: folder)
            }
        }
    }

    /// The general items leave out a kind by its name in the EA item's text, so no other kind's
    /// name may occur there: every kind a collect saves or a sheet or section reads by name is
    /// still listed beside each EA item. The text is a plain string, so no language changes it.
    func testTheEAItemsTextHidesNoOtherKind() throws {
        defer { BoundedFile.resetSizeRefusals() }
        let eaKinds = ["ea-results", "computer-extension-attributes"]
        let engine = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../Sources/JamfReports/Engine").standardizedFileURL
        var kinds = Set(ReportEngine.knownCollectKinds + DataFreshnessHealth.protectKinds
            + DataFreshnessHealth.securityCloudKinds + DataFreshnessHealth.schoolKinds
            + CoreDashboard.computersKinds + CoreDashboard.complianceKinds
            + CoreDashboard.inventorySummaryKinds + CoreDashboard.patchFailureKinds
            + CoreDashboard.updateFailureKinds)
        let listed = kinds.count
        for file in try FileManager.default.contentsOfDirectory(
            at: engine, includingPropertiesForKeys: nil) where file.pathExtension == "swift" {
            let source = try String(contentsOf: file, encoding: .utf8)
            for list in source.matches(of: /names: \[([^\]]*)\]/) {
                for name in list.output.1.matches(of: /"([a-z][a-z0-9_-]+)"/) {
                    kinds.insert(String(name.output.1))
                }
            }
        }
        XCTAssertGreaterThan(kinds.count, listed, "the scan found the spellings read by name")
        XCTAssertTrue(kinds.isSuperset(of: eaKinds))

        for eaKind in eaKinds {
            try rawSnapshot(eaKind, "not json")
            var config = ReportConfig()
            config.customEas = [CustomEAConfig(name: "One", column: "One", type: .text)]
            for kind in kinds.subtracting([eaKind]).sorted() {
                BoundedFile.resetSizeRefusals()
                BoundedFile.noteOtherRefusal(kind: kind, reason: "damaged")
                // As the record spells it, which is what the item prints.
                let printed = try XCTUnwrap(BoundedFile.allOtherRefusals.first?.kind)
                let log = AttentionLog(profile: "p", usesAppRecord: false)
                AttentionLog.$current.withValue(log) {
                    _ = EASheets.load(config: config, workbook: Workbook(), dataDir: dataDir)
                    ReportEngine.reportSizeRefusals(artifact: "tabs", onLine: { _ in })
                }
                XCTAssertEqual(
                    log.changes[.eaSnapshotUnreadable], .raised("\(eaKind) snapshot unreadable"))
                XCTAssertEqual(
                    log.changes[.snapshotNotRead],
                    .raised(
                        "Not read, so left out of reports: \(printed). See the run log for why."),
                    "\(kind) beside \(eaKind)")
            }
            try FileManager.default.removeItem(at: dataDir.appendingPathComponent(eaKind))
        }
    }

    func testUnreadableDefinitionsAreNotReportedAsNoValuesCollected() throws {
        try results([("A", "Present", "x")])
        try rawSnapshot("computer-extension-attributes", #"{"not": "a list"}"#)
        let (wb, written, log) = try writeLogged([
            CustomEAConfig(name: "Has Rows", column: "present", type: .text),
            CustomEAConfig(name: "Empty", column: "other", type: .text),
        ])
        XCTAssertEqual(written, ["Has Rows", "EA Warnings"])
        XCTAssertEqual(
            log.filter { $0.hasPrefix("[warn] computer-extension-attributes") }.count, 1, "\(log)")
        let reason = try XCTUnwrap(try row(try grid(wb, "EA Warnings"), "Empty")[2])
        XCTAssertTrue(
            reason.hasPrefix("snapshot unreadable: computer-extension-attributes"), reason)
        XCTAssertFalse(reason.contains("No values collected"))
    }

    func testBothSnapshotsUnreadableStillWritesTheWarningsTab() throws {
        try rawSnapshot("ea-results", "{")
        try rawSnapshot("computer-extension-attributes", "{")
        let (_, written, log) = try writeLogged([
            CustomEAConfig(name: "One", column: "One", type: .text),
        ])
        XCTAssertEqual(written, ["EA Warnings"])
        XCTAssertEqual(log.filter { $0.hasPrefix("[warn]") }.count, 2, "\(log)")
    }

    // MARK: - generate

    func testSheetsOnlyCanSelectAnEATab() async throws {
        try results([("Mac-1", "FV", "Encrypted")])
        let config = try ConfigLoader.loadFromString("""
        custom_eas:
          - {name: FileVault, column: FV, type: boolean}
        sheets:
          only: [filevault]
        """)
        let tabs = try await generate(config)
        XCTAssertEqual(tabs, ["FileVault"])
    }

    private func generate(_ config: ReportConfig) async throws -> [String] {
        let out = dataDir.appendingPathComponent("out-\(UUID().uuidString)/report.xlsx")
        try await ReportEngine(config: config, dataDir: dataDir)
            .generate(outputURL: out, locateJamfCLI: { nil })
        return try SheetsSettingsTests.tabs(of: out)
    }
}

private final class LineBox: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []

    var append: @Sendable (CLIBridge.LogLine) -> Void {
        { line in
            self.lock.lock(); defer { self.lock.unlock() }
            self.lines.append(line.text)
        }
    }

    var texts: [String] {
        lock.lock(); defer { lock.unlock() }
        return lines
    }
}
