import PDFKit
import XCTest
@testable import JamfReports

/// A workspace confirmed Protect-only that still holds Jamf Pro snapshots from before it dropped
/// Jamf Pro: nothing it reports, sends to a model or records may be sourced from them. The
/// workbook is gated at the plan (`CoreDashboard.protectOnly`); these are the other readers of
/// the same files. The leftover `security` fixture holds 101 devices and FileVault figures,
/// which no Protect source holds, so one in the output names a read of the leftover file.
@MainActor
final class ProtectOnlyLeftoverReadersTests: XCTestCase {
    private let ws = "leftover"
    private let protectOnly = "profiles:\n  protect: leftover\n"

    /// `name` is the profile; its folder is `ProfileName.pathComponent(name)`. `shared` makes the
    /// workspace a shared one, whose `profiles.protect` this Mac must have confirmed.
    private func makeWorkspace(
        name: String? = nil, shared: Bool = false
    ) throws -> (config: ReportConfig, configURL: URL, dataDir: URL) {
        let name = name ?? ws
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-leftover-\(UUID().uuidString)", isDirectory: true)
        let workspace = root.appendingPathComponent(
            ProfileName.pathComponent(name), isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
        addTeardownBlock {
            unsetenv("JRC_TEST_WORKSPACES_ROOT")
            try? FileManager.default.removeItem(at: root)
        }
        let configURL = workspace.appendingPathComponent("config.yaml")
        let text = (shared ? "shared_workspace:\n  enabled: true\n" : "") + protectOnly
        try text.write(to: configURL, atomically: true, encoding: .utf8)
        let dataDir = try WorkspacePaths.dataDir(for: name)
        for kind in ["overview", "security", "computers-v4"] {
            let folder = dataDir.appendingPathComponent(kind, isDirectory: true)
            try TestFixtures.copyDir("jamf-cli-data/\(kind)", to: folder)
            // Stamped as collect names a snapshot, so the summary builder sees it as current.
            let stamp = DateFormatter()
            stamp.dateFormat = "yyyyMMdd'T'HHmmss"
            stamp.locale = Locale(identifier: "en_US_POSIX")
            for file in try FileManager.default.contentsOfDirectory(atPath: folder.path)
            where file.hasSuffix(".json") {
                let url = folder.appendingPathComponent(file)
                let data = try Data(contentsOf: url)
                try FileManager.default.removeItem(at: url)
                try data.write(to: folder.appendingPathComponent(
                    "\(kind)_\(stamp.string(from: Date()))\(file == "\(kind).json" ? "" : "x").json"))
            }
        }
        let protect = dataDir.appendingPathComponent("protect-overview", isDirectory: true)
        try FileManager.default.createDirectory(at: protect, withIntermediateDirectories: true)
        try Data(#"[{"resource":"Computers","section":"Endpoints","value":"1"}]"#.utf8)
            .write(to: protect.appendingPathComponent("protect-overview.json"))
        return (try ConfigLoader.loadFromString(protectOnly), configURL, dataDir)
    }

    /// (a) The HTML report builds its Jamf Pro sections from the newest `overview`, `security`
    /// and the rest, whatever the workspace reports on.
    func testTheHTMLReportReadsNoJamfProSnapshotForAProtectOnlyWorkspace() async throws {
        let (_, _, dataDir) = try makeWorkspace()
        let alerts = dataDir.appendingPathComponent("protect-alerts", isDirectory: true)
        try FileManager.default.createDirectory(at: alerts, withIntermediateDirectories: true)
        try Data(#"[{"status":"New","severity":"High","computer":"mac-1","eventType":"e"}]"#.utf8)
            .write(to: alerts.appendingPathComponent("protect-alerts.json"))
        let config = try ConfigLoader.loadFromString(protectOnly + "protect:\n  enabled: true\n")
        let out = dataDir.deletingLastPathComponent().appendingPathComponent("report.html")
        try await ReportEngine.generateHTML(
            config: config, dataDir: dataDir, outputURL: out,
            workspace: try WorkspaceID(validating: ws), locateJamfCLI: { nil })
        let html = try String(contentsOf: out, encoding: .utf8)
        // The leftover security file's figures: its section anchor and the FileVault line.
        XCTAssertFalse(html.contains("security-controls"), "a security section is built from it")
        // Left in the template's list, the section would still be named as not included.
        XCTAssertFalse(html.contains("Security controls —"), "a Jamf Pro section is asked for")
        XCTAssertTrue(html.contains(#"id="protect-alerts""#), "the Protect sections are still built")
    }

    private let openAlert =
        #"[{"status":"New","severity":"High","computer":"mac-1","eventType":"e"}]"#

    private func put(_ text: String, _ file: String, kind: String, in dataDir: URL) throws {
        let folder = dataDir.appendingPathComponent(kind, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(text.utf8).write(to: folder.appendingPathComponent(file))
    }

    private func protectReport(
        _ dataDir: URL, template: any ReportTemplate = FullInstanceTemplate()
    ) async throws -> (html: String, unread: [String]) {
        let out = dataDir.deletingLastPathComponent().appendingPathComponent("report.html")
        let written = try await ReportEngine.generateHTML(
            config: try ConfigLoader.loadFromString(protectOnly), dataDir: dataDir,
            outputURL: out, workspace: try WorkspaceID(validating: ws), template: template,
            locateJamfCLI: { nil })
        return (try String(contentsOf: out, encoding: .utf8), written.unreadSources.map(\.logName))
    }

    /// A Protect-only report has no other source, so a file it never had, or could not read,
    /// is not "nothing needs attention", nor a fleet with no alerts.
    func testAProtectOnlyReportDoesNotCallAMissingOrUnreadFileClear() async throws {
        let (_, _, dataDir) = try makeWorkspace()
        var report = try await protectReport(dataDir)
        XCTAssertTrue(report.html.contains(
            "No protect-computers snapshot was collected, so no agent was checked."))
        XCTAssertFalse(report.html.contains("Nothing needs attention"))
        XCTAssertTrue(report.html.contains("no protect-alerts snapshot collected"))
        XCTAssertFalse(report.html.contains("no Protect alerts in the snapshot"))
        XCTAssertEqual(report.unread, [], "never collected is not unread")

        try put("[{", "protect-computers.json", kind: "protect-computers", in: dataDir)
        try put("[{", "protect-alerts.json", kind: "protect-alerts", in: dataDir)
        report = try await protectReport(dataDir)
        XCTAssertTrue(report.html.contains(
            "The newest protect-computers file could not be read, so no agent was checked."))
        XCTAssertFalse(report.html.contains("Nothing needs attention"))
        XCTAssertEqual(report.unread, ["the Protect agent files", "the Protect alerts file"])
    }

    func testAProtectOnlyReportDatesTheProtectFilesItReads() async throws {
        let (_, _, dataDir) = try makeWorkspace()
        try put(openAlert, "protect-alerts_20200101T000000.json", kind: "protect-alerts",
                in: dataDir)
        let html = try await protectReport(dataDir).html
        XCTAssertFalse(html.contains("No snapshots were read."))
        XCTAssertTrue(html.contains("Protect alerts (protect-alerts)"), "the appendix row")
        XCTAssertTrue(html.contains("Older data"), "the header says it is not current")
        // Jamf Pro definitions, one of them worded from the leftover `computers` file.
        XCTAssertFalse(html.contains("thresholds.stale_device_days"))
        XCTAssertFalse(html.contains("Security policy in effect"))
    }

    /// The report's pick found nothing and a snapshot arrived before the read: it is left alone,
    /// since no date or source row would name it.
    func testASnapshotThatArrivesBetweenThePickAndTheReadIsNotRead() throws {
        let (_, _, dataDir) = try makeWorkspace()
        let report = HtmlReport(
            config: try ConfigLoader.loadFromString(protectOnly), dataDir: dataDir,
            workspace: try WorkspaceID(validating: ws))
        let inputs = report.loadInputs(for: Set(SectionID.allCases))
        try put(openAlert, "protect-alerts_20200101T000000.json", kind: "protect-alerts",
                in: dataDir)
        try put(#"[{"hostName":"mac-1"}]"#, "protect-computers_20200101T000000.json",
                kind: "protect-computers", in: dataDir)
        if case .notCollected = report.loadProtectAgents(reading: nil) {} else {
            XCTFail("the agents reader picked again")
        }
        if case .notCollected = report.readProtectAlerts(dataDir: dataDir, reading: nil) {} else {
            XCTFail("the alerts reader picked again")
        }
        XCTAssertEqual(report.detailBlock(.protectAlerts, inputs: inputs).omission,
                       "no protect-alerts snapshot collected")
        XCTAssertEqual(report.protectSources(inputs).map(\.kind), [])
    }

    /// Another Mac's files arrive after this report read the older ones.
    func testANewerProtectFileNeitherDatesNorReplacesTheOneRead() throws {
        let (_, _, dataDir) = try makeWorkspace()
        let stamp = "20200101T000000", later = "20260305T060000"
        let agent = #"[{"hostName":"mac-1","serial":"S1"}]"#
        try put(openAlert, "protect-alerts_\(stamp).json", kind: "protect-alerts", in: dataDir)
        try put(agent, "protect-computers_\(stamp).json", kind: "protect-computers", in: dataDir)
        let report = HtmlReport(
            config: try ConfigLoader.loadFromString(protectOnly), dataDir: dataDir,
            workspace: try WorkspaceID(validating: ws))
        let inputs = report.loadInputs(for: Set(SectionID.allCases))
        let read = try XCTUnwrap(inputs.protectAlertsFile.flatMap(FileManager.snapshotDate(of:)))
        XCTAssertEqual(inputs.sources.map(\.date), [read, read])

        try put(openAlert.replacingOccurrences(of: "mac-1", with: "mac-2"),
                "protect-alerts_\(later).json", kind: "protect-alerts", in: dataDir)
        try put(#"[{"hostName":"mac-2","serial":"S2"},{"hostName":"mac-3","serial":"S3"}]"#,
                "protect-computers_\(later).json", kind: "protect-computers", in: dataDir)
        let sources = report.protectSources(inputs)
        XCTAssertEqual(sources.map(\.kind), ["protect-computers", "protect-alerts"])
        XCTAssertEqual(sources.map(\.date), [read, read])
        // The section as the report builds it, and both readers handed the file already picked.
        let table = report.detailBlock(.protectAlerts, inputs: inputs).html
        XCTAssertTrue(table.contains("mac-1"), table)
        XCTAssertFalse(table.contains("mac-2"), "the table is of the file the date names")
        let alerts = report.loadProtectJSON(
            kind: "protect-alerts", dataDir: dataDir,
            reading: try XCTUnwrap(inputs.protectAlertsFile))
        XCTAssertEqual(alerts?.compactMap { $0["computer"] as? String }, ["mac-1"])
        let agents = report.loadProtectAgents(reading: inputs.protectAgentsFile)
        XCTAssertEqual(agents.health?.macs.count, 1, "the older file has one Mac, the newer two")
    }

    /// Readable agents do not stand for the other Protect files.
    func testAProtectOnlyReportDoesNotCallOpenOrUncheckedFindingsClear() async throws {
        let (_, _, dataDir) = try makeWorkspace()
        let stamp = "20260101T000000"
        try put(#"[{"connectionStatus":"Disconnected"}]"#, "protect-computers_\(stamp).json",
                kind: "protect-computers", in: dataDir)
        try put("[]", "protect-signature-versions_\(stamp).json",
                kind: "protect-signature-versions", in: dataDir)
        try put("[]", "protect-installer_\(stamp).json", kind: "protect-installer", in: dataDir)
        try put(#"[{"status":"New","severity":"High"},{"status":"Resolved"}]"#,
                "protect-alerts.json", kind: "protect-alerts", in: dataDir)
        let report = try await protectReport(dataDir)
        XCTAssertTrue(report.html.contains("1 Protect alert is open."))
        XCTAssertTrue(report.html.contains(
            "1 Mac is not connected to Protect, time of disconnection unknown."))
        XCTAssertTrue(report.html.contains("Protect agents were not fully checked: "
            + "Protect published no signature versions."))
        XCTAssertTrue(report.html.contains(
            "Protect agents were not fully checked: Protect gave no installer version."))
        XCTAssertFalse(report.html.contains("Nothing needs attention"))
        XCTAssertEqual(report.unread, [])
    }
    func testAProtectOnlyReportCountsTheMacsNoCheckCouldJudge() async throws {
        let (_, _, dataDir) = try makeWorkspace()
        let stamp = "20260101T000000"
        try put(#"[{"connectionStatus":"Connected","signaturesVersion":100,"version":"6.0.0"},"#
                + #"{"hostname":"m2"}]"#,
                "protect-computers_\(stamp).json", kind: "protect-computers", in: dataDir)
        try put(#"[{"id":"100","created":"2020-01-01T00:00:00Z"}]"#,
                "protect-signature-versions_\(stamp).json",
                kind: "protect-signature-versions", in: dataDir)
        try put(#"[{"installerVersion":"6.0.0"}]"#, "protect-installer_20251201T000000.json",
                kind: "protect-installer", in: dataDir)
        try put("[]", "protect-alerts.json", kind: "protect-alerts", in: dataDir)
        let report = try await protectReport(dataDir)
        for field in ["signature version", "comparable agent version", "connection status"] {
            XCTAssertTrue(
                report.html.contains("1 Mac reports no \(field), so it was not checked."), field)
        }
        XCTAssertFalse(report.html.contains("Nothing needs attention"))
    }

    func testAProtectOnlyReportIsClearOnlyWhenEveryCheckRan() async throws {
        let (_, _, dataDir) = try makeWorkspace()
        let stamp = "20260101T000000"
        let mac = #"[{"connectionStatus":"Connected","signaturesVersion":100,"version":"6.0.0"}]"#
        try put(mac, "protect-computers_\(stamp).json", kind: "protect-computers", in: dataDir)
        try put("[]", "protect-alerts.json", kind: "protect-alerts", in: dataDir)
        // Both baselines are younger than a day at the collection: nothing to judge against.
        try put(#"[{"id":"100","created":"2030-01-01T00:00:00Z"}]"#,
                "protect-signature-versions_\(stamp).json",
                kind: "protect-signature-versions", in: dataDir)
        try put(#"[{"installerVersion":"6.0.0"}]"#, "protect-installer_\(stamp).json",
                kind: "protect-installer", in: dataDir)
        var report = try await protectReport(dataDir)
        XCTAssertTrue(report.html.contains("Protect agents were not fully checked: "
            + "no published signature version is 24 hours old yet."))
        XCTAssertTrue(report.html.contains(
            "Protect agents were not fully checked: installer 6.0.0 first seen "))
        XCTAssertFalse(report.html.contains("Nothing needs attention"))

        try put(#"[{"id":"100","created":"2020-01-01T00:00:00Z"}]"#,
                "protect-signature-versions_\(stamp).json",
                kind: "protect-signature-versions", in: dataDir)
        try put(#"[{"installerVersion":"6.0.0"}]"#, "protect-installer_20251201T000000.json",
                kind: "protect-installer", in: dataDir)
        report = try await protectReport(dataDir)
        XCTAssertTrue(report.html.contains("Nothing needs attention"))
    }

    func testAProtectOnlyReportSaysWhichProtectFileItCouldNotCheck() async throws {
        let (_, _, dataDir) = try makeWorkspace()
        let stamp = "20260101T000000"
        try put(#"[{"connectionStatus":"Connected"}]"#, "protect-computers_\(stamp).json",
                kind: "protect-computers", in: dataDir)
        var report = try await protectReport(dataDir)
        XCTAssertTrue(report.html.contains(
            "No protect-alerts snapshot was collected, so no alert was checked."))
        XCTAssertTrue(report.html.contains("Protect agents were not fully checked: "
            + "protect-signature-versions not collected."))
        XCTAssertFalse(report.html.contains("Nothing needs attention"))

        try put("[{", "protect-alerts.json", kind: "protect-alerts", in: dataDir)
        try put("[{", "protect-signature-versions_\(stamp).json",
                kind: "protect-signature-versions", in: dataDir)
        report = try await protectReport(dataDir)
        XCTAssertTrue(report.html.contains(
            "The newest protect-alerts file could not be read, so no alert was checked."))
        XCTAssertTrue(report.html.contains("protect-signature-versions could not be read."))
        // The computers file was read, so the agent rows are in the report: only a baseline
        // is missing, and neither the log nor the sheet may say the agents were left out.
        XCTAssertEqual(report.unread, [
            "some Protect agent data", "the Protect alerts file",
        ])
        XCTAssertEqual(
            UnreadSource.protectAgentBaselines.sentence,
            "Some Protect agent data could not be read, so some agent checks were left out.")
    }

    /// The alert count, the detail and the partial verdict come from one read: a file that
    /// reads once and then fails cannot leave a report that counts an alert, lists none and
    /// calls itself complete.
    func testAProtectOnlyReportReadsItsAlertsOnce() async throws {
        let (_, _, dataDir) = try makeWorkspace()
        try put(openAlert, "protect-alerts.json", kind: "protect-alerts", in: dataDir)
        let spoil: @Sendable (URL) -> Void = { url in
            if url.lastPathComponent == "protect-alerts.json" {
                try? Data("[{".utf8).write(to: url)
            }
        }
        let report = try await BoundedFile.$afterSnapshotRead.withValue(spoil) {
            try await protectReport(dataDir)
        }
        XCTAssertTrue(report.html.contains("mac-1"), "the detail comes from the read that counted")
        XCTAssertFalse(report.html.contains("the newest protect-alerts file could not be read"))
        XCTAssertEqual(report.unread, [])
        let file = dataDir.appendingPathComponent("protect-alerts/protect-alerts.json")
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "[{", "the hook ran")
    }

    /// The Executive template lists no Protect section, and every other one it lists reads Jamf
    /// Pro, so without the Protect sections the report would hold nothing.
    func testATemplateWithNoProtectSectionStillShowsThemForAProtectOnlyWorkspace() async throws {
        let (_, _, dataDir) = try makeWorkspace()
        try put(openAlert, "protect-alerts.json", kind: "protect-alerts", in: dataDir)
        let html = try await protectReport(dataDir, template: ExecutiveTemplate()).html
        XCTAssertTrue(html.contains(#"id="protect-alerts""#))
    }

    /// The PDF has the HTML's sections, so it names a refused block as the HTML run does.
    func testThePDFRunNamesARefusedBlock() async throws {
        let (_, _, dataDir) = try makeWorkspace()
        let lines = Lines()
        let out = dataDir.deletingLastPathComponent().appendingPathComponent("report.pdf")
        _ = try? await ReportEngine.generatePDF(
            config: try ConfigLoader.loadFromString("profiles:\n  protect: other\n"),
            dataDir: dataDir, outputURL: out, workspace: try WorkspaceID(validating: ws),
            limits: .patient, locateJamfCLI: { nil }, onLine: { lines.add($0.text) })
        XCTAssertTrue(lines.all.contains { $0.contains("profiles block is refused") },
                      "\(lines.all)")
    }

    /// A School workspace reads the same Protect files through the same tabs.
    func testASchoolReportNamesADamagedProtectComputersFileBehindASkippedTab() async throws {
        let (_, _, dataDir) = try makeWorkspace()
        try put("[{", "protect-computers_20260101T000000.json",
                kind: "protect-computers", in: dataDir)
        let config = try ConfigLoader.loadFromString("""
            profiles:
              jamf_school: leftover
              protect: leftover-protect
            protect:
              enabled: true
            sheets:
              skip: [Protect Computers]
            """)
        let out = dataDir.deletingLastPathComponent().appendingPathComponent("school.xlsx")
        let lines = Lines()
        let failures = try await ReportEngine.schoolGenerate(
            config: config, dataDir: dataDir, outputURL: out, onLine: { lines.add($0.text) })
        XCTAssertEqual(failures.map(\.sheet), ["Protect agents"])
        XCTAssertTrue(lines.all.contains { $0.contains("Protect agents left out") },
                      "the Protect tabs' warnings reach the School run log: \(lines.all)")
    }

    /// `[]` and `null` are how jamf-cli prints an empty list: no Macs, not a damaged file.
    func testAnEmptyProtectComputersListIsNotADamagedFile() async throws {
        for text in ["[]", "null"] {
            let (config, _, dataDir) = try makeWorkspace()
            try put(text, "protect-computers.json", kind: "protect-computers", in: dataDir)
            let out = dataDir.deletingLastPathComponent().appendingPathComponent("report.xlsx")
            let pro = try await ReportEngine(
                config: config, dataDir: dataDir, workspace: WorkspaceID(ws))
                .generate(outputURL: out,
                          template: CustomTemplate(includedSheets: [.protectOverview]),
                          locateJamfCLI: { nil })
            XCTAssertEqual(pro.map(\.sheet), [], text)
            let school = try await ReportEngine.schoolGenerate(
                config: try ConfigLoader.loadFromString("""
                    profiles:
                      jamf_school: leftover
                      protect: leftover-protect
                    protect:
                      enabled: true
                    sheets:
                      skip: [Protect Computers]
                    """),
                dataDir: dataDir, outputURL: out)
            XCTAssertEqual(school.map(\.sheet), [], text)
        }
    }

    /// A School workbook with no tab does not open, and would count as the newest report.
    func testASchoolRunWithNothingToListSavesNoWorkbook() async throws {
        let (_, _, dataDir) = try makeWorkspace()
        try put("[]", "protect-alerts.json", kind: "protect-alerts", in: dataDir)
        let config = try ConfigLoader.loadFromString("""
            profiles:
              jamf_school: leftover
              protect: leftover-protect
            protect:
              enabled: true
            sheets:
              only: [Protect Alerts]
            """)
        let out = dataDir.deletingLastPathComponent().appendingPathComponent("school.xlsx")
        do {
            try await ReportEngine.schoolGenerate(
                config: config, dataDir: dataDir, outputURL: out)
            XCTFail("a workbook with no tab was saved")
        } catch {
            guard case ReportEngineError.noTabs = error else { return XCTFail("\(error)") }
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: out.path))
    }

    /// The PDF takes the sections the HTML report does: a template's Jamf Pro sections would be
    /// built over whatever Pro snapshots are left in the folder.
    @MainActor
    func testTheProtectOnlyPDFHoldsNoJamfProSection() async throws {
        let (config, _, dataDir) = try makeWorkspace()
        let out = dataDir.deletingLastPathComponent().appendingPathComponent("report.pdf")
        try await ReportEngine.generatePDF(
            config: config, dataDir: dataDir, outputURL: out,
            workspace: try WorkspaceID(validating: ws), template: FullInstanceTemplate(),
            limits: .patient, locateJamfCLI: { nil })
        let text = try XCTUnwrap(PDFDocument(url: out)?.string)
        XCTAssertTrue(text.contains("Needs attention"), "positive control: \(text)")
        XCTAssertFalse(text.contains("Security controls"), "a Jamf Pro section: \(text)")
    }

    /// The counts in Needs attention are plural sentences of their own.
    func testAProtectOnlyReportCountsSeveralOpenAlerts() async throws {
        let (_, _, dataDir) = try makeWorkspace()
        let alert = #"{"status":"New","severity":"High","computer":"mac-1","eventType":"e"}"#
        try put("[\(alert),\(alert)]", "protect-alerts.json", kind: "protect-alerts", in: dataDir)
        let html = try await protectReport(dataDir).html
        XCTAssertTrue(html.contains("2 Protect alerts are open."))
    }

    func testAProtectOnlyReportCountsSeveralMacsNotChecked() async throws {
        let (_, _, dataDir) = try makeWorkspace()
        try put(#"[{"connectionStatus":"Connected"},{"hostname":"a"},{"hostname":"b"}]"#,
                "protect-computers_20260101T000000.json", kind: "protect-computers", in: dataDir)
        let html = try await protectReport(dataDir).html
        XCTAssertTrue(html.contains(
            "2 Macs report no connection status, so they were not checked."))
    }

    func testAProtectOnlyReportCountsSeveralDisconnectionsWithNoTime() async throws {
        let (_, _, dataDir) = try makeWorkspace()
        let gone = #"{"connectionStatus":"Disconnected"}"#
        try put("[\(gone),\(gone)]", "protect-computers_20260101T000000.json",
                kind: "protect-computers", in: dataDir)
        let html = try await protectReport(dataDir).html
        XCTAssertTrue(html.contains(
            "2 Macs are not connected to Protect, time of disconnection unknown."))
    }

    /// "Protect sections only" is said of a workspace this Mac had accepted as Protect-only,
    /// and of no other whose block is refused.
    func testARefusedBlockSaysProtectSectionsOnlyOnlyWhenTheReportHoldsThoseAlone() throws {
        let shared = "shared_workspace:\n  enabled: true\n"
        let refused = "profiles:\n  protect: other\n"
        let (_, configURL, _) = try makeWorkspace(shared: true)
        func note() throws -> String {
            try XCTUnwrap(EnvironmentProfiles.reportRefusalNote(
                config: try ConfigLoader.load(from: configURL), workspace: ws))
        }
        let support = AppSupport.directory()
        _ = SharedConfigPin.check(profile: ws, appSupport: support)
        try (shared + refused).write(to: configURL, atomically: true, encoding: .utf8)
        let accepted = try note()
        XCTAssertTrue(accepted.contains("Protect sections only"), accepted)

        let (_, localURL, _) = try makeWorkspace(name: "never-accepted")
        try refused.write(to: localURL, atomically: true, encoding: .utf8)
        let never = try XCTUnwrap(EnvironmentProfiles.reportRefusalNote(
            config: try ConfigLoader.load(from: localURL), workspace: "never-accepted"))
        XCTAssertTrue(never.contains("keeps every section"), never)
        XCTAssertFalse(never.contains("Protect sections only"), never)
    }

    /// (c) The narrative's figures go to a model, so a Jamf Pro figure from the leftover
    /// snapshots must not be built for a Protect-only workspace.
    func testTheNarrativeBuildsNoJamfProFiguresForAProtectOnlyWorkspace() throws {
        let (_, configURL, dataDir) = try makeWorkspace()
        XCTAssertNil(ReportNarrative.input(configURL: configURL, dataDir: dataDir, workspace: ws))
    }

    /// (d) The day's summary feeds Historical Trends: a Protect-only day has no Jamf Pro line.
    func testTheDailySummaryOfAProtectOnlyWorkspaceHoldsNoJamfProFigure() async throws {
        let (config, _, dataDir) = try makeWorkspace()
        let out = dataDir.deletingLastPathComponent().appendingPathComponent("report.xlsx")
        try await ReportEngine(config: config, dataDir: dataDir, workspace: WorkspaceID(ws))
            .generate(outputURL: out, locateJamfCLI: { nil })
        // Collect's finalize writes a Protect-only day's summary; a report run writes none, so
        // the folder is absent or holds no summary of today.
        let dir = try WorkspacePaths.summariesDir(for: ws)
        let files = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        XCTAssertEqual(files.filter { $0.hasPrefix("summary_") }, [])
    }

    /// (e) The Cover and the manifest name a tenant URL read from the newest `overview`: a
    /// Protect-only workspace has no tenant, and a leftover file names a retired one.
    func testTheCoverNamesNoTenantFromALeftoverOverview() async throws {
        let (config, _, dataDir) = try makeWorkspace()
        try Data(#"[{"jamf_url":"https://retired.example.com"}]"#.utf8).write(
            to: dataDir.appendingPathComponent("overview/overview_20990101T000000.json"))
        let out = dataDir.deletingLastPathComponent().appendingPathComponent("report.xlsx")
        try await ReportEngine(config: config, dataDir: dataDir, workspace: WorkspaceID(ws))
            .generate(outputURL: out, locateJamfCLI: { nil })
        let cover = try XCTUnwrap(XLSXReader.tabs(of: out).first)
        XCTAssertFalse(
            cover.rows.flatMap { $0 }.map(\.description).joined().contains("retired.example.com"))
    }

    /// The Custom checklist picks among the Protect sheets: an unticked tab, which can list
    /// host names, is not written, and every other template writes them all.
    func testAProtectOnlyWorkbookWritesOnlyTheTickedSheets() async throws {
        let (config, _, dataDir) = try makeWorkspace()
        for kind in ["protect-alerts", "protect-computers"] {
            try TestFixtures.copyDir(
                "jamf-cli-data/\(kind)", to: dataDir.appendingPathComponent(kind))
        }
        let out = dataDir.deletingLastPathComponent().appendingPathComponent("report.xlsx")
        func tabs(_ template: any ReportTemplate) async throws -> [String] {
            try await ReportEngine(config: config, dataDir: dataDir, workspace: WorkspaceID(ws))
                .generate(outputURL: out, template: template, locateJamfCLI: { nil })
            return try XLSXReader.tabs(of: out).map(\.name)
        }
        let all = try await tabs(FullInstanceTemplate())
        XCTAssertTrue(all.contains("Protect Computers"), "positive control: \(all)")
        let picked = try await tabs(CustomTemplate(
            includedSheets: [.executiveSummary, .protectAlerts, .protectOverview]))
        XCTAssertEqual(picked, ["Protect Overview", "Protect Alerts"])
        let executive = try await tabs(ExecutiveTemplate())
        XCTAssertEqual(executive, all, "only the Custom ticks pick among the Protect tabs")
    }

    /// A tab with nothing to list is not written. Ticked on its own it saves no file: a workbook
    /// with no tabs does not open, and "run collect" would be wrong for data that was collected.
    func testATickedTabWithNothingToListSavesNoWorkbook() async throws {
        let (config, _, dataDir) = try makeWorkspace()
        for kind in ["protect-alerts", "protect-plans"] {
            let folder = dataDir.appendingPathComponent(kind, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data("[]".utf8).write(to: folder.appendingPathComponent("\(kind).json"))
        }
        let out = dataDir.deletingLastPathComponent().appendingPathComponent("report.xlsx")
        for sheet in [SheetID.protectAlerts, .protectPlans] {
            do {
                try await ReportEngine(config: config, dataDir: dataDir, workspace: WorkspaceID(ws))
                    .generate(outputURL: out,
                              template: CustomTemplate(includedSheets: [sheet]),
                              locateJamfCLI: { nil })
                XCTFail("\(sheet.rawValue): a workbook with no tab was saved")
            } catch {
                XCTAssertTrue(error.localizedDescription.contains("had anything to list"),
                              "\(sheet.rawValue): \(error.localizedDescription)")
                XCTAssertEqual((error as? ReportEngineError)?.saysWhyNoWorkbook, true,
                               "the screens show this reason, not the exit code")
            }
            XCTAssertFalse(FileManager.default.fileExists(atPath: out.path), sheet.rawValue)
        }
    }

    /// A Protect-only workspace keeps its old Jamf Pro folders: its tabs read none of them, so
    /// with no Protect data the run says to collect, and the Cover alone is not a workbook.
    func testJamfProLeftoversAreNotCollectedProtectData() async throws {
        let (config, _, dataDir) = try makeWorkspace()
        try FileManager.default.removeItem(
            at: dataDir.appendingPathComponent("protect-overview", isDirectory: true))
        let out = dataDir.deletingLastPathComponent().appendingPathComponent("report.xlsx")
        for sheets in [[SheetID.protectAlerts], [.cover, .protectAlerts]] {
            do {
                try await ReportEngine(config: config, dataDir: dataDir, workspace: WorkspaceID(ws))
                    .generate(outputURL: out,
                              template: CustomTemplate(includedSheets: sheets),
                              locateJamfCLI: { nil })
                XCTFail("\(sheets.map(\.rawValue)): a workbook was saved")
            } catch {
                if case ReportEngineError.noCachedData = error {} else {
                    XCTFail("\(sheets.map(\.rawValue)): \(error.localizedDescription)")
                }
            }
            XCTAssertFalse(FileManager.default.fileExists(atPath: out.path))
        }
    }

    /// Protect Overview's agents block reads the computers file too: unticking Protect Computers,
    /// which fails on a damaged one by name, must not leave a run that dropped the agents complete.
    func testAnUntickedComputersTabDoesNotHideADamagedComputersFile() async throws {
        let (config, _, dataDir) = try makeWorkspace()
        try put(#"[{"resource":"Computers","section":"Endpoints","value":"1"}]"#,
                "protect-overview.json", kind: "protect-overview", in: dataDir)
        try put("[{", "protect-computers.json", kind: "protect-computers", in: dataDir)
        let out = dataDir.deletingLastPathComponent().appendingPathComponent("report.xlsx")
        func failed(_ template: any ReportTemplate) async throws -> [String] {
            try await ReportEngine(config: config, dataDir: dataDir, workspace: WorkspaceID(ws))
                .generate(outputURL: out, template: template, locateJamfCLI: { nil })
                .map(\.sheet)
        }
        let unticked = try await failed(CustomTemplate(includedSheets: [.protectOverview]))
        XCTAssertEqual(unticked, ["Protect agents"])
        let all = try await failed(FullInstanceTemplate())
        XCTAssertEqual(all, ["Protect Computers"], "one file is named once")
    }

    /// "Nothing to list" is not the reason when a ticked tab's file could not be read.
    func testATickedTabWithAnUnreadableFileIsNotCalledEmpty() async throws {
        let (config, _, dataDir) = try makeWorkspace()
        try put(#"{"error":"x"}"#, "protect-alerts.json", kind: "protect-alerts", in: dataDir)
        try put("{}", "protect-computers.json", kind: "protect-computers", in: dataDir)
        // Without its own rows the Overview's tab rests on the agents block alone.
        try FileManager.default.removeItem(at: dataDir.appendingPathComponent("protect-overview"))
        let out = dataDir.deletingLastPathComponent().appendingPathComponent("report.xlsx")
        for (sheet, kind) in [(SheetID.protectAlerts, "protect-alerts"),
                              (.protectOverview, "protect-computers")] {
            do {
                try await ReportEngine(config: config, dataDir: dataDir, workspace: WorkspaceID(ws))
                    .generate(outputURL: out,
                              template: CustomTemplate(includedSheets: [sheet]),
                              locateJamfCLI: { nil })
                XCTFail("\(sheet.rawValue): a workbook with no tab was saved")
            } catch {
                let why = error.localizedDescription
                XCTAssertFalse(why.contains("had anything to list"), "\(sheet.rawValue): \(why)")
                XCTAssertTrue(why.contains(kind), "\(sheet.rawValue): \(why)")
            }
            XCTAssertFalse(FileManager.default.fileExists(atPath: out.path), sheet.rawValue)
        }
    }

    /// (g) The unmanaged switch and an earlier collect's site-limited verdict are both facts
    /// about Jamf Pro: a Protect-only workbook, run card and group report say neither.
    func testNoJamfProScopeNoteReachesAProtectOnlyReport() async throws {
        let (_, configURL, dataDir) = try makeWorkspace()
        try SiteScopeRecord(
            scope: .limited(computers: SiteScope.Seen(seen: 3, total: 9), mobileDevices: nil),
            collectedAt: Date(), profile: ws
        ).save(stateDir: dataDir.appendingPathComponent("state", isDirectory: true))
        let scoped = "devices:\n  exclude_unmanaged: true\nprotect:\n  enabled: true\n"

        func cells(_ yaml: String) async throws -> String {
            try yaml.write(to: configURL, atomically: true, encoding: .utf8)
            let out = dataDir.deletingLastPathComponent().appendingPathComponent("report.xlsx")
            try await ReportEngine(
                config: try ConfigLoader.loadFromString(yaml), dataDir: dataDir,
                workspace: WorkspaceID(ws)
            ).generate(outputURL: out, locateJamfCLI: { nil })
            return try XLSXReader.tabs(of: out).flatMap(\.rows).flatMap { $0 }
                .map(\.description).joined(separator: "\n")
        }

        let protect = try await cells(protectOnly + scoped)
        XCTAssertFalse(protect.contains("limited to some sites"), "the site-limit sentence")
        XCTAssertFalse(protect.contains("Unmanaged Devices"), "the Cover row")
        XCTAssertFalse(protect.contains("count every device"), "a Protect tab's note")
        XCTAssertNil(SiteScope.persisted(profile: ws).summary, "the run card's Scope fact")
        XCTAssertEqual(FleetReportEmitter.siteScopeNotes(profiles: [ws]), [])
        XCTAssertEqual(ConfigDoctorService.siteScopeRows(profile: ws), [], "Config Doctor's row")

        // The same files are read for a Jamf Pro workspace, so the absences are the gate.
        let jamfPro = try await cells(scoped)
        XCTAssertTrue(jamfPro.contains("limited to some sites"))
        XCTAssertTrue(jamfPro.contains("Unmanaged Devices"))
        XCTAssertTrue(jamfPro.contains("count every device"))
        XCTAssertNotNil(SiteScope.persisted(profile: ws).summary)
        XCTAssertFalse(ConfigDoctorService.siteScopeRows(profile: ws).isEmpty)
    }

    /// The group reports: the workspace keeps a row with no Mac count, and its old Jamf Pro day
    /// adds nothing to the group's figures.
    func testTheGroupReportsTakeNoJamfProFigureFromAProtectOnlyWorkspace() throws {
        let (_, _, dataDir) = try makeWorkspace()
        let out = dataDir.deletingLastPathComponent()
        func day(_ date: String, _ devices: Int) -> DailySummary {
            DailySummary(
                date: date, totalDevices: devices, fileVaultPct: nil, compliancePct: nil,
                staleCount: nil, osCurrentPct: nil, crowdstrikePct: nil, patchPct: nil)
        }
        let days = [
            "pro": [day("2026-11-01", 90), day("2026-12-01", 100)],
            ws: [day("2026-11-01", 7), day("2026-12-01", 0)],
        ]
        let group = ReportGroup(name: "g", workspaces: ["pro", ws])
        let csv = try XCTUnwrap(FleetReportEmitter.emit(
            group: group, lookbackDays: 7, timestamp: "t", outputDir: out,
            summariesFor: { days[$0] ?? [] }))
        let macs = try String(contentsOf: csv, encoding: .utf8)
            .split(separator: "\n").first { $0.hasPrefix("Macs,") }
        XCTAssertEqual(macs?.hasPrefix("Macs,100,90,"), true, "\(macs ?? "no Macs line")")
        let xlsx = try XCTUnwrap(FleetWorkbookEmitter.emit(
            group: group, lookbackDays: 7, timestamp: "t", outputDir: out,
            summariesFor: { days[$0] ?? [] }))
        let row = try XLSXReader.tabs(of: xlsx).flatMap(\.rows)
            .first { $0.first?.description == XLSXReader.Cell.text(ws).description && $0.count > 1 }
        XCTAssertEqual(
            row?[1].description, XLSXReader.Cell.text("\u{2014}").description,
            "no Mac count, not 0")
    }

    /// (f) The inventory CSV reads the leftover `computers` and `ea-results` snapshots.
    func testTheInventoryCSVIsRefusedForAProtectOnlyWorkspace() async throws {
        let (_, _, dataDir) = try makeWorkspace()
        let out = dataDir.deletingLastPathComponent().appendingPathComponent("inventory.csv")
        do {
            try await ReportEngine.inventoryCSV(
                profile: ws, workspacePaths: WorkspacePaths.self, outputURL: out)
            XCTFail("an inventory was built from leftover Jamf Pro snapshots")
        } catch ReportEngineError.noJamfPro {
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: out.path))
    }

    /// A shared workspace whose `profiles.protect` the file now holds but this Mac pinned as
    /// another value: unconfirmed, so every gate leaves it as a Jamf Pro workspace.
    private func makeUnconfirmedWorkspace() throws -> (config: ReportConfig, configURL: URL, dataDir: URL) {
        let made = try makeWorkspace(shared: true)
        try "shared_workspace:\n  enabled: true\nprofiles:\n  protect: pinned-other\n".write(
            to: made.configURL, atomically: true, encoding: .utf8)
        _ = SharedConfigPin.check(profile: ws, appSupport: AppSupport.directory())
        try ("shared_workspace:\n  enabled: true\n" + protectOnly).write(
            to: made.configURL, atomically: true, encoding: .utf8)
        return (try ConfigLoader.load(from: made.configURL), made.configURL, made.dataDir)
    }

    /// The Generate sheet and the engine ask one question, so they cannot disagree.
    func testTheSheetAndTheEngineAgreeOnWhichWorkspaceIsProtectOnly() throws {
        _ = try makeWorkspace()
        XCTAssertTrue(EnvironmentProfiles.showsProtectOnlyReport(workspace: ws))
        let (config, _, _) = try makeUnconfirmedWorkspace()
        XCTAssertFalse(EnvironmentProfiles.showsProtectOnlyReport(workspace: ws))
        XCTAssertFalse(EnvironmentProfiles.showsProtectOnlyReport(config: config, workspace: ws))
        let state = GenerateSheetState()
        state.noJamfPro = true
        state.protectOnlyWorkbook = EnvironmentProfiles.showsProtectOnlyReport(workspace: ws)
        XCTAssertTrue(state.offeredTypes.contains(.csv), "the full workbook, so the full choices")
        XCTAssertEqual(state.offeredSheetGroups.flatMap(\.sheets).count,
                       CustomSheetGroup.allGroups.flatMap(\.sheets).count)
    }

    /// An unconfirmed workspace is a Jamf Pro workspace to every reader: HTML, summary and
    /// narrative still build from its Jamf Pro snapshots.
    func testAnUnconfirmedProtectOnlyWorkspaceKeepsTheHTMLTheSummaryAndTheNarrative() async throws {
        let (config, configURL, dataDir) = try makeUnconfirmedWorkspace()
        let out = dataDir.deletingLastPathComponent().appendingPathComponent("report.html")
        try await ReportEngine.generateHTML(
            config: config, dataDir: dataDir, outputURL: out,
            workspace: try WorkspaceID(validating: ws), locateJamfCLI: { nil })
        XCTAssertTrue(try String(contentsOf: out, encoding: .utf8).contains("security-controls"))
        XCTAssertNotNil(ReportNarrative.input(configURL: configURL, dataDir: dataDir, workspace: ws))
        let xlsx = dataDir.deletingLastPathComponent().appendingPathComponent("report.xlsx")
        try await ReportEngine(config: config, dataDir: dataDir, workspace: WorkspaceID(ws))
            .generate(outputURL: xlsx, locateJamfCLI: { nil })
        let files = try FileManager.default.contentsOfDirectory(
            atPath: try WorkspacePaths.summariesDir(for: ws).path)
        XCTAssertFalse(files.filter { $0.hasPrefix("summary_") }.isEmpty, "today's summary is written")
    }

    /// A local, unpinned workspace whose block names another workspace's login is refused: it
    /// confirms nothing for any caller, and the config read keeps the refusal rather than naming
    /// a Jamf Pro login, which would lift it.
    func testARefusedBlockConfirmsNothingAndStaysRefused() throws {
        let (_, configURL, _) = try makeWorkspace()
        try "profiles:\n  protect: other\n".write(to: configURL, atomically: true, encoding: .utf8)
        let environment = EnvironmentProfiles.read(workspace: ws)
        XCTAssertNotNil(environment.refusal(workspace: ws))
        XCTAssertFalse(environment.isConfirmedProtectOnly(workspace: ws), "a refused block")
        let read = WorkspaceConfigRead.readEnvironment(profile: ws).profiles
        XCTAssertNotNil(read.refusal(workspace: ws), "the config read lifted the refusal")
    }

    /// The folder name of a profile holding a colon is percent-encoded. The gate must ask under
    /// the profile name: under the folder's, the block names another workspace, is refused, and
    /// the narrative would be built from leftover figures.
    func testTheNarrativeGateUsesTheProfileNameNotItsEncodedFolder() throws {
        let name = "po:1"
        let (_, configURL, dataDir) = try makeWorkspace(name: name)
        try "profiles:\n  protect: \"po:1\"\n".write(
            to: configURL, atomically: true, encoding: .utf8)
        XCTAssertNotEqual(configURL.deletingLastPathComponent().lastPathComponent, name)
        XCTAssertTrue(EnvironmentProfiles.showsProtectOnlyReport(workspace: name))
        XCTAssertNil(
            ReportNarrative.input(configURL: configURL, dataDir: dataDir, workspace: name))
    }

    /// The newest daily summary can be a Jamf Pro day written before the workspace dropped Jamf
    /// Pro: its device count and stale figure are not a Protect report's, and the Needs attention
    /// sentences and the Macs fact read the newest one. The PDF builds the same inputs and
    /// sections as the HTML report.
    func testAJamfProEraSummaryIsNotReadForAProtectOnlyReport() throws {
        let (config, _, dataDir) = try makeWorkspace()
        let dir = try WorkspacePaths.summariesDir(for: ws)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let day = String(ISO8601DateFormatter().string(from: Date()).prefix(10))
        try JSONSerialization.data(withJSONObject: [
            "date": day, "totalDevices": 4321, "source": "jamf-cli", "staleCount": 77,
        ]).write(to: dir.appendingPathComponent("summary_\(day).json"))
        var report = HtmlReport(config: config, dataDir: dataDir)
        report.workspace = try WorkspaceID(validating: ws)
        let inputs = report.loadInputs(for: Set(SectionID.allCases))
        XCTAssertTrue(inputs.summaries.isEmpty, "the Jamf Pro day was read")
        XCTAssertTrue(inputs.sources.isEmpty, "no Jamf Pro snapshot is listed as a source")
        // The same folder is readable by a Jamf Pro workspace, so the empty result is the gate.
        var jamfPro = HtmlReport(config: try ConfigLoader.loadFromString(""), dataDir: dataDir)
        jamfPro.workspace = try WorkspaceID(validating: ws)
        XCTAssertEqual(jamfPro.loadInputs(for: Set(SectionID.allCases)).summaries.count, 1)
        let kept = ReportEngine.htmlSections(
            of: FullInstanceTemplate(), config: config, workspace: try WorkspaceID(validating: ws))
        XCTAssertFalse(kept.contains(.securityTiles) || kept.isEmpty, "\(kept)")
    }

    /// (g) The period report reads the daily summaries and the `ea-results` snapshots, which a
    /// Protect-only workspace holds only from before it dropped Jamf Pro.
    func testThePeriodReportIsRefusedForAProtectOnlyWorkspace() throws {
        let (_, configURL, _) = try makeWorkspace()
        let summaries = try WorkspacePaths.summariesDir(for: ws)
        try FileManager.default.createDirectory(at: summaries, withIntermediateDirectories: true)
        try Data(#"{"date":"2026-04-01","totalDevices":9,"fileVaultPct":50,"source":"test"}"#.utf8)
            .write(to: summaries.appendingPathComponent("summary_2026-04-01.json"))
        let kind = ReportPeriod.Kind.explicit(start: Date(timeIntervalSince1970: 0), end: Date())

        XCTAssertTrue(PeriodReportService.catalog(profile: ws).isEmpty)
        XCTAssertNil(PeriodReportService.resolvedPeriod(profile: ws, kind: kind))
        XCTAssertThrowsError(try PeriodReportService.generate(
            profile: ws, kind: kind, metricIDs: [])) { error in
            XCTAssertEqual(error as? PeriodReportService.ServiceError, .noJamfPro)
        }

        // The same files in a Jamf Pro workspace are a period's figures.
        try "".write(to: configURL, atomically: true, encoding: .utf8)
        XCTAssertFalse(PeriodReportService.catalog(profile: ws).isEmpty)
        XCTAssertNotNil(PeriodReportService.resolvedPeriod(profile: ws, kind: kind))
    }
}

private final class Lines: @unchecked Sendable {
    private let lock = NSLock()
    private var texts: [String] = []
    func add(_ text: String) { lock.withLock { texts.append(text) } }
    var all: [String] { lock.withLock { texts } }
}
