import XCTest
@testable import JamfReports

/// A section left out of the HTML report because its newest snapshot was refused says so, with
/// the sentence the run log carries: a refusal is not an absence. The Needs attention clear
/// line, the PDF's log and the readers that feed the report follow the same rule.
@MainActor
final class RefusedSectionOmissionTests: XCTestCase {

    private var root: URL!
    private var data: URL { root.appendingPathComponent("data", isDirectory: true) }

    private final class Lines: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [String] = []
        func add(_ line: CLIBridge.LogLine) { lock.withLock { stored.append(line.text) } }
        var all: [String] { lock.withLock { stored } }
    }

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-omission-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        BoundedFile.resetSizeRefusals()
    }

    override func tearDown() async throws {
        BoundedFile.resetSizeRefusals()
        try? FileManager.default.removeItem(at: root)
    }

    /// A newest file that is a folder, which `read` refuses as "not a regular file".
    private func refusedFolder(_ kind: String, stamp: String = "20261219T080000") throws {
        try FileManager.default.createDirectory(
            at: data.appendingPathComponent("\(kind)/\(kind)_\(stamp).json"),
            withIntermediateDirectories: true)
    }

    private func html(refusing kinds: [String], config: ReportConfig = ReportConfig()) async throws
        -> String {
        for kind in kinds { try refusedFolder(kind) }
        return try await generate(config: config)
    }

    private func generate(config: ReportConfig = ReportConfig()) async throws -> String {
        let out = root.appendingPathComponent("refused.html")
        try await ReportEngine.generateHTML(
            config: config, dataDir: data, outputURL: out,
            workspace: try WorkspaceID(validating: "refused"), locateJamfCLI: { nil },
            onLine: { _ in })
        return try String(contentsOf: out, encoding: .utf8)
    }

    // MARK: - Sections

    /// Each section is named by its own title in the report's list of what it left out, and the
    /// reason is the refusal, never "no <kind> snapshot" or a count of nothing.
    func testEverySectionLeftOutForARefusedSnapshotSaysItWasRefused() async throws {
        let cases: [(SectionID, String)] = [
            (.securityTiles, "security"), (.osAdoptionChart, "security"),
            (.complianceBands, "device-compliance"),
            (.patchBar, "patch-status"), (.patchQueue, "patch-status"),
            (.patchVersionHistory, "patch-status"),
            (.policyTable, "policy-status"), (.profileTable, "profile-status"),
            (.appTable, "app-status"), (.cleanupAnalysis, "classic-policies"),
            (.interventionList, "computers"), (.purchaseCohorts, "computers"),
            (.buildingBreakdown, "computers"), (.departmentBreakdown, "computers"),
        ]
        let report = try await html(refusing: Array(Set(cases.map(\.1))).sorted())
        for (section, kind) in cases {
            let line = "\(section.title) — the \(kind) snapshot was not read: not a regular file"
            XCTAssertTrue(
                report.contains(HtmlSectionFormatters.escapeHTML(line)), "\(section): \(kind)")
        }
    }

    /// A `patch-status` file that is there and cut off, or a link carrying the newest name, is
    /// named by the patch chart and the patch queue as not read, never "no patch-status
    /// snapshot": the same rule as a refused file, through the shared row reader.
    func testAPatchStatusFileThatCannotBeReadIsNamedByTheChartAndTheQueue() async throws {
        let folder = data.appendingPathComponent("patch-status", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let older = folder.appendingPathComponent("patch-status_20261218T080000.json")
        try Data(#"[{"title": "Safari", "compliance_pct": "90%", "on_other": 3}]"#.utf8)
            .write(to: older)
        let newest = folder.appendingPathComponent("patch-status_20261219T080000.json")
        for (label, plant): (String, () throws -> Void) in [
            ("cut off", { try Data("[{\"title\":".utf8).write(to: newest) }),
            ("a link", {
                try? FileManager.default.removeItem(at: newest)
                try FileManager.default.createSymbolicLink(at: newest, withDestinationURL: older)
            }),
        ] {
            BoundedFile.resetSizeRefusals()
            try plant()
            let report = try await generate()
            for section in [SectionID.patchBar, .patchQueue] {
                let prefix = "\(section.title) — the patch-status snapshot was not read: "
                XCTAssertTrue(
                    report.contains(HtmlSectionFormatters.escapeHTML(prefix)),
                    "\(label): \(section)")
            }
            XCTAssertFalse(report.contains("no patch-status snapshot"), label)
        }
    }

    /// A reader that takes several spellings is asked about every one: a section built from the
    /// second spelling's file names that file, not "no snapshot".
    func testASectionNamesARefusedSnapshotUnderItsOtherSpelling() async throws {
        let cases: [(SectionID, String)] = [
            (.interventionList, "computers-list"), (.cleanupAnalysis, "policies"),
        ]
        let report = try await html(refusing: cases.map(\.1))
        for (section, kind) in cases {
            let line = "\(section.title) — the \(kind) snapshot was not read: not a regular file"
            XCTAssertTrue(
                report.contains(HtmlSectionFormatters.escapeHTML(line)), "\(section): \(kind)")
        }
    }

    /// The catalog reads a dozen kinds under several spellings, so it asks for all of them: the
    /// last spelling of the last kind is named when no other catalog kind has a count. (Apart
    /// from the run above, which also refuses `classic-policies`, a catalog kind: the first
    /// refused one is the one named.)
    func testTheCatalogLeftOutForARefusedKindSaysItWasRefused() async throws {
        let report = try await html(refusing: ["ios-profiles"])
        let line = "\(SectionID.orgInfo.title) — the ios-profiles snapshot was not read: "
            + "not a regular file"
        XCTAssertTrue(report.contains(HtmlSectionFormatters.escapeHTML(line)))
    }

    /// "None found" for unused packages is a claim about the packages list: with that snapshot
    /// refused the tab says it was not counted and shows no number, since 0 would be a count.
    func testCleanupAnalysisDoesNotCallARefusedPackagesListClean() throws {
        try refusedFolder("packages")
        let report = HtmlReport(config: ReportConfig().withDefaults(), dataDir: data)
        XCTAssertTrue(report.loadJSONList(kinds: ["packages"]).isEmpty)
        let policies: [[String: Any]] = [
            ["general": ["name": "Disabled Policy", "enabled": false], "scope": [:]],
            ["general": ["name": "Active", "enabled": true], "scope": ["all_computers": true],
             "package_configuration": ["packages": [["id": "1"]]]],
        ]
        let html = report.buildCleanupAnalysis(
            classicPolicies: policies, classicProfiles: [], packages: [], scripts: []).html
        let tab = try XCTUnwrap(html.range(
            of: #"id="ctab-unused-packages"[\s\S]*?</button>"#, options: .regularExpression))
        XCTAssertTrue(html[tab].contains(#"<span class="cleanup-badge">?</span>"#), "\(html[tab])")
        let pane = try XCTUnwrap(html.range(
            of: #"id="cpane-unused-packages"[\s\S]*?</div>"#, options: .regularExpression))
        XCTAssertTrue(
            html[pane].contains("the packages snapshot was not read: not a regular file"),
            "\(html[pane])")
        XCTAssertFalse(html[pane].contains("None found"), "\(html[pane])")
    }

    /// With a refused packages or scripts list and nothing else to clean up, the section says the
    /// list was not read, not that there is nothing to clean up "or unused packages or scripts".
    func testCleanupAnalysisWithNothingElseToListNamesARefusedPackagesOrScriptsList() throws {
        let policies: [[String: Any]] = [
            ["general": ["name": "Active", "enabled": true], "scope": ["all_computers": true]],
        ]
        for kind in ["packages", "scripts"] {
            BoundedFile.resetSizeRefusals()
            try refusedFolder(kind)
            let report = HtmlReport(config: ReportConfig().withDefaults(), dataDir: data)
            XCTAssertTrue(report.loadJSONList(kinds: [kind]).isEmpty)
            let block = report.buildCleanupAnalysis(
                classicPolicies: policies, classicProfiles: [], packages: [], scripts: [])
            XCTAssertEqual(
                block.omission, "the \(kind) snapshot was not read: not a regular file", kind)
        }
    }

    /// Buildings and departments that no Mac names are "unassigned" only when the list that names
    /// them was read: with it refused, rows that carry only ids say the list was not read.
    func testABreakdownOfRowsThatCarryOnlyIdsNamesARefusedBuildingsOrDepartmentsList() throws {
        let rows: [[String: Any]] = [["userAndLocation": ["buildingId": "5", "departmentId": "7"]]]
        for kind in ["buildings", "departments"] {
            BoundedFile.resetSizeRefusals()
            try refusedFolder(kind)
            let report = HtmlReport(config: ReportConfig().withDefaults(), dataDir: data)
            XCTAssertTrue(report.loadJSONList(kinds: [kind]).isEmpty)
            let block = kind == "buildings"
                ? report.buildBuildingBreakdown(computersInventory: rows)
                : report.buildDepartmentBreakdown(computersInventory: rows)
            XCTAssertEqual(
                block.omission, "the \(kind) snapshot was not read: not a regular file", kind)
        }
        BoundedFile.resetSizeRefusals()
        let clean = HtmlReport(config: ReportConfig().withDefaults(), dataDir: data)
        XCTAssertEqual(
            clean.buildBuildingBreakdown(computersInventory: rows).omission,
            "every Mac is unassigned", "nothing refused: the old reading stands")
    }

    /// The Protect alerts section picks its file through the shared picker: `protect-alerts/` a
    /// link and an older flat file beside it does not show that file's alerts as current.
    func testProtectAlertsFromALinkedFolderDoNotFallBackToAnOlderFlatFile() throws {
        let elsewhere = root.appendingPathComponent("elsewhere", isDirectory: true)
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: data.appendingPathComponent("protect-alerts"), withDestinationURL: elsewhere)
        let alert = #"[{"status":"New","severity":"High","title":"older alert"}]"#
        try Data(alert.utf8).write(
            to: data.appendingPathComponent("protect-alerts_20261201T080000.json"))
        let report = HtmlReport(config: ReportConfig().withDefaults(), dataDir: data)
        let block = report.buildProtectAlerts(protectDataDir: data)
        XCTAssertEqual(block.omission, "the newest protect-alerts file could not be read")
        XCTAssertEqual(BoundedFile.allOtherRefusals.map(\.kind), ["protect-alerts"])
    }

    // MARK: - A damaged newest file

    /// The cleanup section reads packages, scripts and policies through `loadJSONList`: a newest
    /// file there that is cut off is recorded as a refused one is; an empty list and `null` are not.
    func testAListReadOfADamagedNewestFileIsRecordedAndAnEmptyOrNullOneIsNot() throws {
        try damaged("packages")
        let report = HtmlReport(config: ReportConfig().withDefaults(), dataDir: data)
        XCTAssertTrue(report.loadJSONList(kinds: ["packages"]).isEmpty)
        XCTAssertEqual(BoundedFile.allOtherRefusals.map(\.kind), ["packages"])
        for text in ["[]", "null"] {
            BoundedFile.resetSizeRefusals()
            try damaged("scripts", text)
            XCTAssertTrue(report.loadJSONList(kinds: ["scripts"]).isEmpty)
            XCTAssertEqual(BoundedFile.allOtherRefusals, [], text)
        }
    }

    /// `null` is a list's empty answer: reading it counts as reading it, so an earlier "not
    /// read" item for the kind can clear. A cut-off file does not count.
    func testANullListReadByTheListReaderCountsAsRead() throws {
        try damaged("scripts", "null")
        try damaged("packages")
        let report = HtmlReport(config: ReportConfig().withDefaults(), dataDir: data)
        let log = AttentionLog(profile: "omission-test", usesAppRecord: false)
        AttentionLog.$current.withValue(log) {
            _ = report.loadJSONList(kinds: ["scripts"])
            _ = report.loadJSONList(kinds: ["packages"])
            XCTAssertTrue(AttentionLog.wasReadable(anyOf: ["scripts"]))
            XCTAssertFalse(AttentionLog.wasReadable(anyOf: ["packages"]), "positive control")
        }
    }

    func testANullListReadForTheReportsSectionsCountsAsRead() throws {
        try damaged("policy-status", "null")
        try damaged("overview")
        let report = HtmlReport(config: ReportConfig().withDefaults(), dataDir: data)
        let log = AttentionLog(profile: "omission-test", usesAppRecord: false)
        AttentionLog.$current.withValue(log) {
            _ = report.loadInputs(for: [])
            XCTAssertTrue(AttentionLog.wasReadable(anyOf: ["policy-status"]))
            XCTAssertFalse(AttentionLog.wasReadable(anyOf: ["overview"]), "positive control")
        }
    }

    private func damaged(_ kind: String, _ text: String = #"{"cut off":"#) throws {
        let file = data.appendingPathComponent("\(kind)/\(kind)_20261219T080000.json")
        try FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
    }

    /// A newest file that is cut off or is not a list reads as no rows and, before, as no
    /// snapshot. It is recorded as a refused one is, so the section, the run log and Needs
    /// attention all say the file was not read.
    func testASectionLeftOutForADamagedNewestSnapshotSaysItWasNotRead() async throws {
        try damaged("security")
        let report = try await html(refusing: [])
        let line = "\(SectionID.securityTiles.title) — the security snapshot was not read: "
            + "not a list of rows"
        XCTAssertTrue(report.contains(HtmlSectionFormatters.escapeHTML(line)), "no section line")
        XCTAssertFalse(report.contains("Nothing needs attention right now"), "clear line")
        XCTAssertEqual(BoundedFile.allOtherRefusals.map(\.kind), ["security"])
    }

    /// An empty list is a measured nothing and `null` is no rows (the empty answer of a list some
    /// kinds print that way): neither is damage.
    func testAnEmptyOrNullNewestSnapshotIsNotDamage() throws {
        for text in ["[]", "null"] {
            BoundedFile.resetSizeRefusals()
            try damaged("security", text)
            _ = HtmlReport(config: ReportConfig().withDefaults(), dataDir: data)
                .loadInputs(for: [])
            XCTAssertEqual(BoundedFile.allOtherRefusals, [], text)
        }
    }

    /// jamf-cli prints `[]` for no Macs, so a computers file that holds `null` is damage and is
    /// recorded as a cut-off one is; `[]` is a measured nothing. So is the audit's, beside what
    /// `auditNotRead` tells the report: the record is what opens the Needs attention item.
    func testANullListWhereTheKindIsNeverPrintedEmptyIsRecordedAndAnEmptyOneIsNot() throws {
        let report = HtmlReport(config: ReportConfig().withDefaults(), dataDir: data)
        for kind in ["computers", "audit"] {
            BoundedFile.resetSizeRefusals()
            try damaged(kind, "null")
            let inputs = report.loadInputs(for: [])
            XCTAssertEqual(
                BoundedFile.allOtherRefusals,
                [.init(kind: kind, reason: "null where a list is expected")], kind)
            XCTAssertEqual(inputs.auditNotRead, kind == "audit", kind)
            BoundedFile.resetSizeRefusals()
            try damaged(kind, "[]")
            _ = report.loadInputs(for: [])
            XCTAssertEqual(BoundedFile.allOtherRefusals, [], "\(kind) []")
        }
    }

    /// A report built on a computers file that holds `null` leaves its Mac sections out as not
    /// read, in the refusal's words, not as if no computers snapshot had been collected.
    func testASectionLeftOutForANullComputersSnapshotSaysItWasNotRead() async throws {
        try damaged("computers", "null")
        let report = try await html(refusing: [])
        XCTAssertTrue(
            report.contains("the computers snapshot was not read: null where a list is expected"),
            "no section says it")
        XCTAssertFalse(report.contains("no computers snapshot"), "read as never collected")
    }

    /// The overview can give the total while the security report was refused: the tiles hold no
    /// shares, and the block says why instead of showing them blank.
    func testSecurityControlsShownForATotalAloneSayTheReportWasRefused() throws {
        try refusedFolder("security")
        let report = HtmlReport(config: ReportConfig().withDefaults(), dataDir: data)
        var inputs = report.loadInputs(for: [])
        inputs.totalDevices = 12
        let html = report.buildSecurityControls(inputs).html
        XCTAssertTrue(
            html.contains("<p class=\"block-note\">the security snapshot was not read: "
                + "not a regular file</p>"), html)
    }

    /// The workbook's boundary (`CoreDashboard.computersListError`) decides the run: a computers
    /// file that reads and gives no list is an unread source in every template; a refused one
    /// keeps its refusal record and is not.
    func testAComputersFileWithNoListIsAnUnreadSourceAndARefusedOneIsNot() async throws {
        let out = root.appendingPathComponent("boundary.html")
        let workspace = try WorkspaceID(validating: "boundary")
        let folder = data.appendingPathComponent("computers", isDirectory: true)
        func unread(_ template: any ReportTemplate) async throws -> [UnreadSource] {
            BoundedFile.resetSizeRefusals()
            return try await ReportEngine.generateHTML(
                config: ReportConfig(), dataDir: data, outputURL: out, workspace: workspace,
                template: template, locateJamfCLI: { nil }, onLine: { _ in }).unreadSources
        }
        for text in ["null", #"[{"id":"#, #"{"name":"Mac-1"}"#, "[1]"] {
            try damaged("computers", text)
            for template: any ReportTemplate in [FullInstanceTemplate(), ExecutiveTemplate()] {
                let named = try await unread(template)
                XCTAssertEqual(named, [.computersSnapshot], "\(text) \(template)")
            }
        }
        for text in ["[]", #"{"results":[]}"#, #"{"results":[{"id":"1","name":"Mac-1"}]}"#] {
            try damaged("computers", text)
            let listed = try await unread(FullInstanceTemplate())
            XCTAssertEqual(listed, [], text)
            XCTAssertEqual(BoundedFile.allOtherRefusals, [], text)
        }
        try FileManager.default.removeItem(at: folder)
        try oversized("computers")
        let tooLarge = try await unread(FullInstanceTemplate())
        XCTAssertEqual(tooLarge, [])
        try FileManager.default.removeItem(at: folder)
        try refusedFolder("computers")
        let notAFile = try await unread(FullInstanceTemplate())
        XCTAssertEqual(notAFile, [])
    }

    /// A file over the read limit that takes no disk.
    private func oversized(_ kind: String, stamp: String = "20261219T080000") throws {
        let file = data.appendingPathComponent("\(kind)/\(kind)_\(stamp).json")
        try FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        XCTAssertTrue(FileManager.default.createFile(atPath: file.path, contents: nil))
        let handle = try FileHandle(forWritingTo: file)
        try handle.truncate(atOffset: UInt64(BoundedFile.limit(forKind: kind) + 1))
        try handle.close()
    }

    /// A snapshot over the size limit is the same: the section says so in the size sentence.
    func testASectionLeftOutForAnOversizedSnapshotSaysItWasRefused() async throws {
        try oversized("policy-status")
        let report = try await html(refusing: [])
        XCTAssertTrue(
            report.contains("\(SectionID.policyTable.title) — the policy-status snapshot is "),
            "the section names the size refusal")
    }

    // MARK: - Needs attention

    /// "Nothing needs attention" is a claim about what was read: with a snapshot refused it says
    /// what was left out, so a reader does not take an unread fleet for a healthy one.
    func testNeedsAttentionDoesNotClearAFleetWhoseSnapshotWasRefused() async throws {
        let report = try await html(refusing: ["security"])
        let clear = try XCTUnwrap(report.range(
            of: #"<p class="attention-clear">[^<]*</p>"#, options: .regularExpression))
        let text = String(report[clear])
        XCTAssertTrue(
            text.contains("the security snapshot was not read: not a regular file"), text)
        XCTAssertFalse(text.contains("Nothing needs attention right now."), text)
    }

    /// Every refusal is named, the size ones first, as the run's error names them.
    func testNeedsAttentionNamesEveryRefusalOfTheRun() async throws {
        try oversized("policy-status")
        let report = try await html(refusing: ["patch-status"])
        let clear = try XCTUnwrap(report.range(
            of: #"<p class="attention-clear">[^<]*</p>"#, options: .regularExpression))
        let text = String(report[clear])
        let size = try XCTUnwrap(text.range(of: "the policy-status snapshot is "))
        let other = try XCTUnwrap(text.range(
            of: "; the patch-status snapshot was not read: not a regular file."))
        XCTAssertLessThan(size.lowerBound, other.lowerBound, text)
    }

    /// The lines that fired were measured without the refused snapshot, so it is named beside them
    /// too, not only when nothing else needs attention.
    func testNeedsAttentionNamesARefusalBesideTheLinesThatFired() throws {
        let report = HtmlReport(config: ReportConfig().withDefaults(), dataDir: data)
        var inputs = report.loadInputs(for: [])
        BoundedFile.noteOtherRefusal(kind: "patch-status", reason: BoundedFile.notAListReason)
        inputs.binaryMissingCount = 2
        let block = report.buildNeedsAttention(inputs, shown: [])
        XCTAssertTrue(block.contains("Jamf binary"), block)
        XCTAssertTrue(
            block.contains("Left out of this report: the patch-status snapshot was not read"),
            block)
    }

    /// With nothing refused the line is what it was.
    func testNeedsAttentionClearLineIsUnchangedWhenNothingWasRefused() async throws {
        let report = try await html(refusing: [])
        XCTAssertTrue(report.contains(
            "<p class=\"attention-clear\">Nothing needs attention right now.</p>"))
    }

    // MARK: - One process, several runs

    private func cleanRun(pdf: Bool) async throws -> (report: String, lines: [String]) {
        let other = root.appendingPathComponent("clean", isDirectory: true)
        let folder = other.appendingPathComponent("data", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let lines = Lines()
        let workspace = try WorkspaceID(validating: "clean")
        let out = other.appendingPathComponent(pdf ? "clean.pdf" : "clean.html")
        if pdf {
            try await ReportEngine.generatePDF(
                config: ReportConfig(), dataDir: folder, outputURL: out, workspace: workspace,
                limits: .patient, locateJamfCLI: { nil }, onLine: lines.add)
            return ("", lines.all)
        }
        try await ReportEngine.generateHTML(
            config: ReportConfig(), dataDir: folder, outputURL: out, workspace: workspace,
            locateJamfCLI: { nil }, onLine: lines.add)
        return (try String(contentsOf: out, encoding: .utf8), lines.all)
    }

    /// The record is process-wide and every run resets it first, so a workspace generated after
    /// one that refused a snapshot (the app generating twice, or two workspaces) does not carry
    /// that refusal in its list, its Needs attention line or its log.
    func testARunDoesNotCarryARefusalAnEarlierRunInTheProcessRecorded() async throws {
        _ = try await html(refusing: ["security"])
        let afterHTML = try await cleanRun(pdf: true)
        XCTAssertFalse(
            afterHTML.lines.contains { $0.contains("was not read") }, "\(afterHTML.lines)")

        try refusedFolder("patch-status")
        try await ReportEngine.generatePDF(
            config: ReportConfig(), dataDir: data, outputURL: root.appendingPathComponent("a.pdf"),
            workspace: try WorkspaceID(validating: "refused"), limits: .patient,
            locateJamfCLI: { nil }, onLine: { _ in })
        let afterPDF = try await cleanRun(pdf: false)
        XCTAssertFalse(afterPDF.report.contains("was not read"), "a refusal of an earlier run")
        XCTAssertTrue(afterPDF.report.contains(
            "<p class=\"attention-clear\">Nothing needs attention right now.</p>"))
        XCTAssertFalse(
            afterPDF.lines.contains { $0.contains("was not read") }, "\(afterPDF.lines)")
    }

    // MARK: - The PDF's log

    /// The PDF builds the same HTML sections, so a refusal is a `[warn]` line in its run log as
    /// it is for the HTML report and the workbook.
    func testAPDFRunLogsAnySnapshotItWasRefused() async throws {
        try refusedFolder("security")
        let lines = Lines()
        try await ReportEngine.generatePDF(
            config: ReportConfig(), dataDir: data,
            outputURL: root.appendingPathComponent("refused.pdf"),
            workspace: try WorkspaceID(validating: "refused"), limits: .patient,
            locateJamfCLI: { nil }, onLine: lines.add)
        XCTAssertTrue(
            lines.all.contains(
                "[warn] the security snapshot was not read: not a regular file: its data is "
                    + "left out of the PDF"),
            "\(lines.all)")
    }

    /// A PDF built without a source it could not read says which, and the run ends partial (exit 7)
    /// with the same `[partial]` line the HTML report writes: a `null` audit is a damaged file, so
    /// the file on disk is whole but not complete.
    func testAPDFWithoutAnUnreadAuditReturnsItAndEndsPartial() async throws {
        let folder = data.appendingPathComponent("audit", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("null".utf8).write(to: folder.appendingPathComponent("audit_20261219T080000.json"))
        let unread = try await ReportEngine.generatePDF(
            config: ReportConfig(), dataDir: data,
            outputURL: root.appendingPathComponent("audit.pdf"),
            workspace: try WorkspaceID(validating: "refused"), limits: .patient,
            locateJamfCLI: { nil },
            onLine: { _ in })
        XCTAssertEqual(unread.count, 1, "\(unread)")
        XCTAssertEqual(
            CLIBridge.reportExit(sheetFailures: unread.count), CLIBridge.exitCodePartialFailure)
        XCTAssertTrue(CLIBridge.reportWasWritten(exit: CLIBridge.exitCodePartialFailure))
        let line = CLIBridge.reportWrittenLine(
            "PDF report", file: "audit.pdf", unreadSources: unread).text
        XCTAssertTrue(line.hasPrefix("[partial] PDF report written without 1 unread source(s): "), line)

        let clean = try await ReportEngine.generatePDF(
            config: ReportConfig(), dataDir: root.appendingPathComponent("none"),
            outputURL: root.appendingPathComponent("clean.pdf"),
            workspace: try WorkspaceID(validating: "refused"), limits: .patient,
            locateJamfCLI: { nil },
            onLine: { _ in })
        XCTAssertTrue(clean.isEmpty, "a folder with no audit is not an unread audit: \(clean)")
    }

    /// A sections run over a computers file that holds `null` or is cut off raises the Needs
    /// attention item and logs one warning naming the file, as the journey table's built binary
    /// does; a sections or PDF run with nothing to refuse clears nothing the tabs run raised.
    func testASectionsRunRaisesTheNotReadItemAndAnotherWithNothingToRefuseClearsNone() async throws {
        let folder = data.appendingPathComponent("computers", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for text in ["null", #"[{"id": "#] {
            BoundedFile.resetSizeRefusals()
            try Data(text.utf8).write(to: folder.appendingPathComponent(
                "computers_20261219T080000.json"))
            let log = AttentionLog(profile: "omission-test", usesAppRecord: false)
            let lines = Lines()
            try await AttentionLog.$current.withValue(log) {
                try await ReportEngine.generateHTML(
                    config: ReportConfig(), dataDir: data,
                    outputURL: root.appendingPathComponent("raised.html"),
                    workspace: try WorkspaceID(validating: "refused"), locateJamfCLI: { nil },
                    onLine: lines.add)
            }
            guard case .raised(let message)? = log.changes[.snapshotNotRead] else {
                return XCTFail("\(text): \(log.changes)")
            }
            XCTAssertTrue(message.contains("computers"), message)
            XCTAssertEqual(
                lines.all.filter { $0.hasPrefix("[warn] the computers snapshot was not read") }.count,
                1, "\(text): \(lines.all)")
        }

        try FileManager.default.removeItem(at: folder)
        BoundedFile.resetSizeRefusals()
        let log = AttentionLog(profile: "omission-test", usesAppRecord: false)
        try await AttentionLog.$current.withValue(log) {
            _ = try await ReportEngine.generateHTML(
                config: ReportConfig(), dataDir: data,
                outputURL: root.appendingPathComponent("clean.html"),
                workspace: try WorkspaceID(validating: "refused"), locateJamfCLI: { nil },
                onLine: { _ in })
            _ = try await ReportEngine.generatePDF(
                config: ReportConfig(), dataDir: data,
                outputURL: root.appendingPathComponent("clean.pdf"),
                workspace: try WorkspaceID(validating: "refused"), limits: .patient,
                locateJamfCLI: { nil },
                onLine: { _ in })
        }
        XCTAssertNil(log.changes[.snapshotNotRead], "\(log.changes)")
        XCTAssertNil(log.changes[.snapshotTooLarge], "\(log.changes)")
    }

    // MARK: - The readers that feed a section

    /// The release dates a report reads (days from release to patch) are the newest merged file;
    /// one that was refused is recorded under its kind, as the other loaders' are.
    func testARefusedReleaseDatesSnapshotIsRecordedUnderItsKind() throws {
        try refusedFolder("patch-release-dates")
        XCTAssertEqual(PatchReleaseDateService.load(dataDir: data), [])
        XCTAssertEqual(BoundedFile.allOtherRefusals.map(\.kind), ["patch-release-dates"])
    }

    /// Only the newest file is the loader's: the dated files `releaseDateLookup` walks record
    /// nothing under the kind, so an older refused day cannot make the report say the release
    /// dates were not read when the newest file was.
    func testARefusedOlderReleaseDatesFileIsNotRecordedUnderTheKind() throws {
        try refusedFolder("patch-release-dates", stamp: "20261201T080000")
        let newest = data.appendingPathComponent(
            "patch-release-dates/patch-release-dates_20261219T080000.json")
        try Data("[]".utf8).write(to: newest)
        XCTAssertEqual(PatchReleaseDateService.load(dataDir: data), [])
        XCTAssertEqual(PatchReleaseDateService.load(from: data.appendingPathComponent(
            "patch-release-dates/patch-release-dates_20261201T080000.json")), [])
        XCTAssertEqual(BoundedFile.allOtherRefusals, [])
    }

    /// A link planted at the newest stamp is the newest file and is refused: the picker does not
    /// drop it, so an older readable day does not stand in for it.
    func testALinkAtTheNewestReleaseDatesStampIsRefusedNotSkipped() throws {
        let folder = data.appendingPathComponent("patch-release-dates", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(#"[{"title_id":"1","title":"T","latest_version":"1","release_date":"2026-01-01"}]"#
            .utf8).write(to: folder.appendingPathComponent("patch-release-dates_20261201T080000.json"))
        let target = root.appendingPathComponent("elsewhere.json")
        try Data("[]".utf8).write(to: target)
        try FileManager.default.createSymbolicLink(
            at: folder.appendingPathComponent("patch-release-dates_20261219T080000.json"),
            withDestinationURL: target)
        XCTAssertEqual(PatchReleaseDateService.load(dataDir: data), [])
        XCTAssertEqual(BoundedFile.allOtherRefusals.map(\.kind), ["patch-release-dates"])
    }

    /// A size refusal is the newest file's too: an oversized older day, walked by the lookup and
    /// the velocity history, is not the release dates the report read.
    func testAnOversizedOlderReleaseDatesFileIsNotRecordedUnderTheKind() throws {
        try oversized("patch-release-dates", stamp: "20261201T080000")
        try Data("[]".utf8).write(to: data.appendingPathComponent(
            "patch-release-dates/patch-release-dates_20261219T080000.json"))
        XCTAssertEqual(PatchReleaseDateService.load(dataDir: data), [])
        XCTAssertEqual(PatchReleaseDateService.load(from: data.appendingPathComponent(
            "patch-release-dates/patch-release-dates_20261201T080000.json")), [])
        XCTAssertEqual(BoundedFile.allSizeRefusals, [])
    }

    /// The Patch queue is left out for a clean newest scan, and the older oversized day behind it
    /// is not what the section says: "no patch-status snapshot" is not a size refusal.
    func testACleanNewestScanBesideAnOversizedOlderDayIsNotNamedOversized() async throws {
        try oversized("patch-status", stamp: "20261201T080000")
        try Data("[]".utf8).write(to: data.appendingPathComponent(
            "patch-status/patch-status_20261219T080000.json"))
        let report = try await html(refusing: [])
        XCTAssertFalse(report.contains("the patch-status snapshot is "))
        XCTAssertEqual(BoundedFile.allSizeRefusals, [])
    }
}
