import XCTest
@testable import JamfReports

/// One rule for every run: it clears a "Not read" item only for a file it read and found
/// readable, never for one it did not read, and raises it for a file it read and could not use.
/// The HTML report alone reads `departments`, the workbook alone `groups`, both `policy-status`.
final class UnreadSnapshotItemTests: XCTestCase {

    nonisolated(unsafe) private var root: URL!
    private let profile = "unread"

    private final class Lines: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [String] = []
        func add(_ line: CLIBridge.LogLine) { lock.withLock { stored.append(line.text) } }
        var all: [String] { lock.withLock { stored } }
    }

    private var data: URL { root.appendingPathComponent("data", isDirectory: true) }

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-unread-\(UUID().uuidString)", isDirectory: true)
        let workspaces = root.appendingPathComponent("Jamf-Reports", isDirectory: true)
        try FileManager.default.createDirectory(
            at: workspaces.appendingPathComponent(profile).appendingPathComponent("automation"),
            withIntermediateDirectories: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", workspaces.path, 1)
        // Enough for the workbook run to write a tab, so it ends in a report.
        try save("overview", #"[{"section":"Jamf Pro","resource":"Version","value":"11.30"}]"#)
        BoundedFile.resetSizeRefusals()
    }

    override func tearDownWithError() throws {
        BoundedFile.resetSizeRefusals()
        unsetenv("JRC_TEST_WORKSPACES_ROOT")
        try? FileManager.default.removeItem(at: root)
    }

    private func save(_ kind: String, _ text: String, stamp: String = "20261220T080000") throws {
        let folder = data.appendingPathComponent(kind, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(text.utf8).write(to: folder.appendingPathComponent("\(kind)_\(stamp).json"))
    }

    /// The kinds the run could not use, read inside it: a recorded run keeps its own.
    @discardableResult
    private func htmlRun(config: ReportConfig = ReportConfig()) async throws -> Set<String> {
        try await AttentionLog.recording(profile: profile) {
            _ = try await ReportEngine.generateHTML(
                config: config, dataDir: data,
                outputURL: root.appendingPathComponent("run.html"),
                workspace: try WorkspaceID(validating: profile), locateJamfCLI: { nil },
                onLine: { _ in })
            return Set(BoundedFile.allOtherRefusals.map(\.kind))
        }
    }

    @discardableResult
    private func workbookRun(onLine: @Sendable @escaping (CLIBridge.LogLine) -> Void = { _ in })
        async throws -> Set<String> {
        let engine = ReportEngine(
            config: ReportConfig(), dataDir: data,
            workspace: try WorkspaceID(validating: profile))
        return try await AttentionLog.recording(profile: profile) {
            _ = try await engine.generate(
                outputURL: root.appendingPathComponent("run.xlsx"), locateJamfCLI: { nil },
                onLine: onLine)
            return Set(BoundedFile.allOtherRefusals.map(\.kind))
        }
    }

    private func message() -> String? {
        AttentionLog.openItems(profile: profile).first { $0.code == .snapshotNotRead }?.message
    }

    /// The HTML run raises it; the workbook run reads the same file and finds no list, so the
    /// item stays, and on its own the workbook run raises it too.
    func testAComputersFileThatIsNotAListKeepsItsItemAcrossBothRuns() async throws {
        for text in [#"{"a":1}"#, "[1]"] {
            try save("computers", text)
            try await htmlRun()
            XCTAssertTrue(message()?.contains("computers") == true, "\(text): html")
            try await workbookRun()
            XCTAssertTrue(message()?.contains("computers") == true, "\(text): workbook")
        }
    }

    /// The daily summary reads the enrollment list past `jamf_cli.max_cache_age_hours`, but only
    /// a report names a list it cannot read, at any age, and a later one over a fresh list
    /// clears it.
    func testAnOldUnreadableEnrollmentListIsNamedByAReportNotByTheSummary() async throws {
        let kind = "device-enrollment-instances"
        let now = try XCTUnwrap(ISO8601Time.parse("2026-12-20T12:00:00Z"))
        let limited = try ConfigLoader.loadFromString("jamf_cli:\n  max_cache_age_hours: 24\n")
        try save(kind, #"{"a":1}"#, stamp: "20261101T080000")
        _ = await AttentionLog.recording(profile: profile) {
            ReportEngine.serverHealthSummaryFigures(
                dataDir: data, landed: [], maxCacheAgeHours: 24, now: now)
        }
        XCTAssertNil(message(), "\(message() ?? "")")
        try await htmlRun(config: limited)
        XCTAssertTrue(message()?.contains(kind) == true, "\(message() ?? "no item")")
        try save(kind, "[]", stamp: "20261220T070000")
        try await htmlRun(config: limited)
        XCTAssertNil(message(), "\(message() ?? "")")
    }

    func testAWorkbookRunAloneRaisesTheItemAndSaysItInTheLog() async throws {
        try save("computers", #"{"a":1}"#)
        let lines = Lines()
        try await workbookRun(onLine: lines.add)
        XCTAssertTrue(message()?.contains("computers") == true, "\(message() ?? "no item")")
        XCTAssertTrue(
            lines.all.contains { $0.hasPrefix("[warn] the computers snapshot was not read") },
            "\(lines.all)")
    }

    func testAnItemForAFileOnlyTheHTMLReportReadsIsClearedByAnHTMLRunAndNotByAWorkbookRun()
        async throws {
        try save("departments", #"{"a":1}"#)
        try await htmlRun()
        XCTAssertTrue(message()?.contains("departments") == true, "\(message() ?? "no item")")
        try save("departments", "[]", stamp: "20261221T080000")
        try await workbookRun()
        XCTAssertTrue(message()?.contains("departments") == true, "\(message() ?? "no item")")
        try await htmlRun()
        XCTAssertNil(message(), "\(message() ?? "")")
    }

    func testAnItemForAFileOnlyTheWorkbookReadsIsNotClearedByAnHTMLRun() async throws {
        try save("groups", #"{"a":1}"#)
        try await workbookRun()
        XCTAssertTrue(message()?.contains("groups") == true, "\(message() ?? "no item")")
        try save("groups", "[]", stamp: "20261221T080000")
        try await htmlRun()
        let item = try XCTUnwrap(
            AttentionLog.openItems(profile: profile).first { $0.code == .snapshotNotRead })
        XCTAssertTrue(item.message.contains("groups"), item.message)
        // Carried over, not seen again.
        XCTAssertEqual(item.count, 1)
        try await workbookRun()
        XCTAssertNil(message(), "\(message() ?? "")")
    }

    func testAnItemForAFileBothReportsReadIsClearedByEither() async throws {
        let cases = [
            ("policy-status", true), ("policy-status", false),
            ("computers", true), ("computers", false),
        ]
        for (index, (kind, byHTML)) in cases.enumerated() {
            try save(kind, #"{"a":1}"#, stamp: "202612\(index * 2 + 10)T090000")
            try await workbookRun()
            XCTAssertTrue(message()?.contains(kind) == true, "run \(index)")
            try save(kind, "[]", stamp: "202612\(index * 2 + 11)T090000")
            if byHTML { try await htmlRun() } else { try await workbookRun() }
            XCTAssertNil(message(), "run \(index): \(message() ?? "")")
        }
    }

    func testARunThatReadsTheFileAndStillCannotUseItLeavesTheItemSeenAgain() async throws {
        try save("computers", #"{"a":1}"#)
        try await htmlRun()
        try await htmlRun()
        let item = try XCTUnwrap(
            AttentionLog.openItems(profile: profile).first { $0.code == .snapshotNotRead })
        XCTAssertEqual(item.count, 2)
        XCTAssertTrue(item.message.contains("computers"), item.message)
    }

    /// One scheduled run can make both reports: a name one of them reads fine goes in that run,
    /// and one either of them could not use stays.
    func testARunWithBothReportsDropsWhatEitherReadFineAndKeepsWhatEitherCouldNotUse()
        async throws {
        try save("groups", #"{"a":1}"#)
        try save("departments", #"{"a":1}"#)
        try await AttentionLog.recording(profile: profile) {
            try await workbookRun()
            try await htmlRun()
        }
        XCTAssertTrue(message()?.contains("departments, groups") == true, "\(message() ?? "")")
        try save("groups", "[]", stamp: "20261221T080000")
        try save("departments", "[]", stamp: "20261221T080000")
        try await AttentionLog.recording(profile: profile) {
            try await workbookRun()
            try await htmlRun()
        }
        XCTAssertNil(message(), "\(message() ?? "")")
    }

    // MARK: The app's report buttons

    /// The buttons go through `CLIBridge`, with no scheduled run or CLI around them to record.
    private func saveInWorkspace(
        _ kind: String, _ text: String, config: String, stamp: String = "20261220T080000"
    ) throws {
        let workspace = try XCTUnwrap(ProfileService.workspaceURL(for: profile))
        try config.write(
            to: workspace.appendingPathComponent("config.yaml"),
            atomically: true, encoding: .utf8)
        let folder = workspace.appendingPathComponent("jamf-cli-data/\(kind)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(text.utf8).write(to: folder.appendingPathComponent("\(kind)_\(stamp).json"))
    }

    private static let proConfig = "output:\n  timestamp_outputs: false\n"

    func testAnHTMLReportMadeInTheAppRaisesTheItem() async throws {
        try saveInWorkspace("computers", "null", config: Self.proConfig)
        let exit = try await CLIBridge().generateHTML(
            profile: profile, outFile: nil, onLine: { _ in })
        XCTAssertEqual(exit, CLIBridge.exitCodePartialFailure)
        XCTAssertTrue(message()?.contains("computers") == true, "\(message() ?? "no item")")
    }

    func testAPDFMadeInTheAppRaisesTheItem() async throws {
        try saveInWorkspace("computers", "null", config: Self.proConfig)
        // Under the workspace: a temporary folder outside it is refused as a destination.
        let workspace = try XCTUnwrap(ProfileService.workspaceURL(for: profile))
        _ = try await CLIBridge().generatePDF(
            profile: profile, outFile: workspace.appendingPathComponent("app.pdf").path,
            onLine: { _ in })
        XCTAssertTrue(message()?.contains("computers") == true, "\(message() ?? "no item")")
    }

    func testASchoolReportMadeInTheAppRaisesTheItem() async throws {
        // An object that is no list of records: the User Groups tab cannot be read.
        try saveInWorkspace(
            SchoolFleetService.userGroupsKind, "{}",
            config: Self.proConfig + "profiles:\n  jamf_school: \(profile)\n")
        _ = try await CLIBridge().schoolGenerate(profile: profile, onLine: { _ in })
        XCTAssertTrue(
            message()?.contains(SchoolFleetService.userGroupsKind) == true,
            "\(message() ?? "no item")")
    }

    /// Every kind a report can refuse is one that same report can clear, both once the file is
    /// gone and once it is good again: a reader that never says so leaves its item open for good.
    func testEveryKindAReportCouldNotReadCanBeClearedByThatReport() async throws {
        let kinds = (ReportEngine.knownCollectKinds + DataFreshnessHealth.protectKinds)
            .filter { $0 != "overview" }
        // A folder where the newest file should be: every reader refuses it.
        for kind in kinds {
            try FileManager.default.createDirectory(
                at: data.appendingPathComponent("\(kind)/\(kind)_20261221T080000.json"),
                withIntermediateDirectories: true)
        }
        let byWorkbook = try await workbookRun()
        let byHTML = try await htmlRun()
        let all = byWorkbook.union(byHTML)
        XCTAssertTrue(
            all.isSuperset(of: [
                "app-installers-deployments", "computers", "departments", "groups",
                "patch-policies", "policy-status", ReportEngine.computerStorageKind,
                ReportEngine.jamfProVersionKind,
            ]), "\(all.sorted())")

        // Kinds saved as an object of their own: neither an empty list nor an empty object.
        let own = [
            ReportEngine.adeDevicesKind: #"{"instances":1,"rows":[]}"#,
            ReportEngine.prestageScopeKind: #"{"serialsByPrestageId":{}}"#,
            ReportEngine.restrictedSoftwareKind: #"{"total":0}"#,
            "log-flushing": #"{"retentionPolicies":[]}"#,
            ReportEngine.jamfProVersionKind: #"{"version":"11.30"}"#,
            "env-stats": #"{"policies":1}"#,
        ]
        try FileManager.default.removeItem(at: data)
        try save("overview", #"[{"section":"Jamf Pro","resource":"Version","value":"11.30"}]"#)
        for (html, refused) in [(false, byWorkbook), (true, byHTML)] {
            let name = html ? "html" : "workbook"
            var stuck = try await unmarked(refused, html: html)
            XCTAssertEqual(stuck.sorted(), [], "\(name): gone, and it did not say it looked")
            // A list, then an object: a kind's reader takes one of the two. The update scan
            // takes neither, only the report a clean one saves.
            stuck = refused
            let scan = try XCTUnwrap(
                ReportEngine.emptyUpdateReport(kind: "update-device-failures"))
            let readable = [
                ("[]", "20261221T090000"), ("{}", "20261221T100000"),
                (String(decoding: scan, as: UTF8.self), "20261221T110000"),
            ]
            for (text, stamp) in readable {
                for kind in stuck { try save(kind, own[kind] ?? text, stamp: stamp) }
                stuck = try await unmarked(stuck, html: html)
            }
            XCTAssertEqual(stuck.sorted(), [], "\(name): raised and never read back")
            for kind in refused {
                try? FileManager.default.removeItem(at: data.appendingPathComponent(kind))
            }
        }
    }

    /// The kinds of `kinds` one report did not mark as read.
    private func unmarked(_ kinds: Set<String>, html: Bool) async throws -> Set<String> {
        try await AttentionLog.recording(profile: profile) {
            if html { try await htmlRun() } else { try await workbookRun() }
            return kinds.filter {
                !AttentionLog.wasReadable(anyOf: CoreDashboard.spellings(of: $0))
            }
        }
    }

    /// Captured jamf-cli output is all readable: a report over it names nothing as not read.
    func testReportsOverCapturedOutputNameNothingAsNotRead() async throws {
        try FileManager.default.removeItem(at: data)
        try TestFixtures.copyDir(TestFixtures.dir("jamf-cli-data"), to: data)
        try await AttentionLog.recording(profile: profile) {
            try await workbookRun()
            XCTAssertEqual(BoundedFile.allOtherRefusals.map(\.sentence).sorted(), [])
            try await htmlRun()
            XCTAssertEqual(BoundedFile.allOtherRefusals.map(\.sentence).sorted(), [])
            for kind in ["departments", "groups", "computers-list"] {
                XCTAssertTrue(AttentionLog.wasReadable(anyOf: [kind]), "\(kind) was not read")
            }
        }
        XCTAssertNil(message(), "\(message() ?? "")")
    }

    /// Deleting the damaged file is a fix too: a report that looks for it and finds none clears it.
    func testAnItemIsClearedOnceAReportLooksForTheFileAndFindsNone() async throws {
        try save("computers", #"{"a":1}"#)
        try await workbookRun()
        XCTAssertTrue(message()?.contains("computers") == true, "\(message() ?? "no item")")
        try FileManager.default.removeItem(at: data.appendingPathComponent("computers"))
        try await workbookRun()
        XCTAssertNil(message(), "\(message() ?? "")")
    }

    /// "Found none" is a look that could be made: a folder that cannot be listed keeps the item,
    /// for the shared picker and for a reader that lists for itself.
    func testAFolderThatCannotBeListedKeepsTheItem() async throws {
        for (kind, byHTML) in [("computers", false), ("app-installers-deployments", true)] {
            let folder = data.appendingPathComponent(kind, isDirectory: true)
            func run() async throws {
                if byHTML { try await htmlRun() } else { try await workbookRun() }
            }
            try save(kind, #"{"a":1}"#)
            try await run()
            XCTAssertTrue(message()?.contains(kind) == true, "\(kind): \(message() ?? "no item")")
            try chmod(0, folder)
            defer { try? chmod(0o700, folder) }
            try await run()
            XCTAssertTrue(message()?.contains(kind) == true, "\(kind): \(message() ?? "no item")")
        }
    }

    /// A folder that cannot be listed answers nothing, so no reader found it empty.
    func testAFolderThatCannotBeListedIsNotFoundNone() async throws {
        let folder = data.appendingPathComponent("computers", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try chmod(0, folder)
        defer { try? chmod(0o700, folder) }
        await AttentionLog.recording(profile: profile) {
            AttentionLog.noteNone(["computers"], in: data)
            XCTAssertFalse(AttentionLog.wasReadable(anyOf: ["computers"]))
        }
    }

    /// The legacy inventory file both reports read raises its item and clears it.
    func testADamagedMobileInventoryFileRaisesTheItem() async throws {
        let kind = MobileFleetService.legacyInventoryKind
        for run in [{ try await self.htmlRun() }, { try await self.workbookRun() }] {
            try save(kind, "not json")
            _ = try await run()
            XCTAssertTrue(message()?.contains(kind) == true, "\(message() ?? "no item")")
            try save(kind, "[]", stamp: "20261221T080000")
            _ = try await run()
            XCTAssertNil(message(), "\(message() ?? "")")
            try FileManager.default.removeItem(at: data.appendingPathComponent(kind))
        }
    }

    /// A failure scan the HTML report cannot use raises its item whatever is wrong with it.
    func testAFailureScanOfTheWrongShapeRaisesTheItem() async throws {
        let shapes = [
            ("patch-device-failures", "{}"), ("patch-device-failures", "[1]"),
            ("update-device-failures", #"[{"foo":1}]"#),
        ]
        for (kind, text) in shapes {
            try save(kind, text)
            try await htmlRun()
            XCTAssertTrue(message()?.contains(kind) == true, "\(text): \(message() ?? "no item")")
            try FileManager.default.removeItem(at: data.appendingPathComponent(kind))
            try await htmlRun()
            XCTAssertNil(message(), "\(text): \(message() ?? "")")
        }
    }

    /// A file that is there and cannot be opened was not read: it raises the item, for the
    /// loaders that pick for themselves as for the shared picker.
    func testAFileThatCannotBeOpenedRaisesTheItem() async throws {
        let kinds = [
            "app-installers-deployments", "device-enrollment-instances",
            ReportEngine.computerStorageKind, ReportEngine.jamfProVersionKind,
        ]
        for kind in kinds {
            try save(kind, "[]")
            let file = data.appendingPathComponent("\(kind)/\(kind)_20261220T080000.json")
            try chmod(0, file)
            defer { try? chmod(0o600, file) }
            try await htmlRun()
            try await workbookRun()
            XCTAssertTrue(message()?.contains(kind) == true, "\(kind): \(message() ?? "no item")")
            try FileManager.default.removeItem(at: data.appendingPathComponent(kind))
        }
    }

    /// A data folder that cannot be listed hides the files beside the kind folders: not "none".
    func testADataFolderThatCannotBeListedKeepsTheItem() async throws {
        try Data(#"{"a":1}"#.utf8).write(
            to: data.appendingPathComponent("computers_20261220T080000.json"))
        try await workbookRun()
        XCTAssertTrue(message()?.contains("computers") == true, "\(message() ?? "no item")")
        try chmod(0o300, data)
        defer { try? chmod(0o700, data) }
        try await workbookRun()
        XCTAssertTrue(message()?.contains("computers") == true, "\(message() ?? "no item")")
    }

    private func chmod(_ mode: Int, _ url: URL) throws {
        try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path)
    }

    /// Protect settings and environment stats are one object, not a list, and a good one is
    /// not named.
    func testAGoodObjectFileIsNotNamed() throws {
        try save(ReportEngine.protectConfigFreezeKind, #"{"configFreeze":true}"#)
        try save("env-stats", #"{"policies":3}"#)
        let core = CoreDashboard(config: ReportConfig(), dataDir: data, workbook: Workbook())
        try core.writeProtectSettings()
        try core.writeEnvironmentStats()
        XCTAssertEqual(BoundedFile.allOtherRefusals.map(\.sentence), [])
    }

    /// A reader that lists for itself names a file it opened and cannot use.
    func testAReaderThatListsForItselfNamesAFileItCannotUse() throws {
        let kinds = [
            DeploymentHealth.Source.appInstallers.kind, DeploymentHealth.Source.patchPolicy.kind,
            ReportEngine.patchTitleConfigurationsKind, ReportEngine.jamfProVersionKind,
            ServerHealth.caKind, ReportEngine.computerStorageKind,
            ReportEngine.protectAnalyticSetsKind,
        ]
        for kind in kinds { try save(kind, #""x""#) }
        _ = DeploymentHealth.load(dataDir: data)
        _ = ManagementHealth.serverVersion(dataDir: data)
        _ = ProtectSetAttachment.load(dataDir: data)
        _ = MacSectionFacts.load(dataDir: data)
        _ = ServerHealth.load(
            dataDir: data, warningDays: 30, now: Date(), optIn: [], maxAgeHours: 0)
        let named = Set(BoundedFile.allOtherRefusals.map(\.kind))
        XCTAssertEqual(Set(kinds).subtracting(named).sorted(), [], "\(named.sorted())")
    }

    /// The mobile, Protect agent and enrollment readers say what they could not use.
    func testTheMobileAgentAndTokenReadersNameAFileTheyCannotUse() throws {
        let kinds = [
            "mobile-devices-list", "classic-ios-profiles", ReportEngine.protectInstallerKind,
            ReportEngine.protectSignatureVersionsKind, "device-enrollment-instances",
        ]
        for kind in kinds { try save(kind, #""x""#) }
        var unread: [String] = []
        _ = MobileFleetService.load(dataDir: data)
        _ = ProtectAgentHealthLoader.loadPublished(dataDir: data, unreadable: &unread)
        _ = ProtectAgentHealthLoader.loadInstaller(
            dataDir: data, now: Date(), unreadable: &unread)
        _ = EnrollmentTokenSnapshot.load(dataDir: data, warningDays: 30)
        let named = Set(BoundedFile.allOtherRefusals.map(\.kind))
        XCTAssertEqual(Set(kinds).subtracting(named).sorted(), [], "\(named.sorted())")
    }

    /// A list that holds something other than records was not read.
    func testAListOfNoRecordsIsNamedByTheReadersThatSkipItsEntries() throws {
        let kinds = [
            ReportEngine.computerStorageKind, ReportEngine.patchTitleConfigurationsKind,
        ]
        for kind in kinds { try save(kind, "[1]") }
        _ = MacSectionFacts.load(dataDir: data)
        _ = DeploymentHealth.load(dataDir: data)
        let named = Set(BoundedFile.allOtherRefusals.map(\.kind))
        XCTAssertEqual(Set(kinds).subtracting(named).sorted(), [], "\(named.sorted())")
    }

    /// The scan and audit tabs ask more of a file than a list of records, and say so.
    func testTheWorkbookNamesAScanOrAuditItsTabCannotUse() async throws {
        try save("update-device-failures", #"[{"foo":1}]"#)
        try save("patch-device-failures", #"{"results":[]}"#)
        try save("audit", #"{"results":[]}"#)
        let named = try await workbookRun()
        for kind in ["update-device-failures", "patch-device-failures", "audit"] {
            XCTAssertTrue(named.contains(kind), "\(kind): \(named.sorted())")
        }
    }

    /// The HTML report says it could not read a scan, and the item says it too.
    func testTheHTMLReportNamesAScanItCannotRead() async throws {
        try save("update-device-failures", "[{")
        try await htmlRun()
        XCTAssertTrue(
            message()?.contains("update-device-failures") == true, "\(message() ?? "no item")")
    }

    /// jamf-cli prints `[]` for no findings, so a `null` audit is damage in either report.
    func testANullAuditRaisesAndKeepsTheItemInBothReports() async throws {
        try save("audit", "null")
        try await htmlRun()
        XCTAssertTrue(message()?.contains("audit") == true, "\(message() ?? "no item")")
        try await workbookRun()
        try await htmlRun()
        XCTAssertTrue(message()?.contains("audit") == true, "\(message() ?? "no item")")
    }

    /// A `results` envelope is a list: the tab shows its rows and the file is read.
    func testAResultsEnvelopeFillsItsTab() throws {
        try save(
            "software-installs",
            #"{"results":[{"title":"App Nine","version":"1","device_count":2}]}"#)
        let book = Workbook()
        try CoreDashboard(config: ReportConfig(), dataDir: data, workbook: book)
            .writeSoftwareInstalls()
        let texts = (book.sheet(named: "Software Installs")?.dedupedCells ?? []).compactMap {
            if case .string(let text) = $0.value { text } else { nil }
        }
        XCTAssertTrue(texts.contains("App Nine"), "\(texts)")
        XCTAssertEqual(BoundedFile.allOtherRefusals.map(\.sentence), [])
    }

    /// A report of the run that could not use a file keeps its name, though a later report of
    /// the same run reads it fine.
    func testANameOneReportOfTheRunCouldNotUseStaysThroughTheRun() {
        let log = AttentionLog(profile: profile, usesAppRecord: false)
        AttentionLog.$current.withValue(log) {
            BoundedFile.noteOtherRefusal(kind: "groups", reason: BoundedFile.notAListReason)
            ReportEngine.reportSizeRefusals(artifact: "tabs") { _ in }
            BoundedFile.resetSizeRefusals()
            AttentionLog.noteReadable(["groups"])
            ReportEngine.reportSizeRefusals(artifact: "sections") { _ in }
        }
        guard case .raised(let message)? = log.changes[.snapshotNotRead] else {
            return XCTFail("\(log.changes)")
        }
        XCTAssertTrue(message.contains("groups"), message)
    }

    /// An item written before the names were stored keeps them only in its message, which is
    /// cut at its length limit: whole names come back, never a half one nothing could clear.
    func testACutMessageLeavesNoHalfNameBehind() async throws {
        let kinds = (10...21).map { "kind-with-a-long-name-\($0)" }
        let written = "Not read, so left out of reports: \(kinds.joined(separator: ", "))"
        try plantItem(String(written.prefix(AttentionItem.maxMessageLength)))
        await runReading([kinds[0]])
        XCTAssertEqual(storedKinds(), Array(kinds[1...3]))
        await runReading(kinds)
        XCTAssertNil(message(), "\(message() ?? "")")
    }

    /// A list cut before the last sentence ends in part of a name too: 2.12.0 keeps no `kinds`,
    /// so an item it writes back has only that message.
    func testANameCutBeforeTheLastSentenceIsNotListed() async throws {
        try plantItem(
            "Not read, so left out of reports: computers, groups, kind-with-a…. "
                + "See the run log for why.")
        await runReading(["computers", "groups"])
        XCTAssertNil(message(), "\(message() ?? "")")
    }

    private func storedKinds() -> [String]? {
        AttentionLog.openItems(profile: profile).first { $0.code == .snapshotNotRead }?.kinds
    }

    /// A run that read `readable` and found nothing new to say.
    private func runReading(_ readable: [String]) async {
        BoundedFile.resetSizeRefusals()
        await AttentionLog.recording(profile: profile) {
            for kind in readable { AttentionLog.noteReadable([kind]) }
            ReportEngine.reportSizeRefusals(artifact: "tabs") { _ in }
        }
    }

    private func mobileRunTooLarge() async -> [String]? {
        await AttentionLog.recording(profile: profile) {
            _ = MobileFleetService.load(dataDir: data)
            ReportEngine.reportSizeRefusals(artifact: "tabs") { _ in }
        }
        return AttentionLog.openItems(profile: profile)
            .first { $0.code == .snapshotTooLarge }?.kinds
    }

    /// The mobile devices list is filed under its reader's kind, not the text before its stamp,
    /// so the item stays while the file is refused and clears once it reads.
    func testAnOversizedMobileListUnderAnOddNameClearsOnceItReads() async throws {
        let folder = data.appendingPathComponent("mobile-devices-list", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("odd:name_20261220T080000.json")
        try Data().write(to: file)
        let handle = try FileHandle(forWritingTo: file)
        try handle.truncate(atOffset: UInt64(BoundedFile.limit(forKind: "mobile-devices-list") + 1))
        try handle.close()
        var kinds = await mobileRunTooLarge()
        XCTAssertEqual(kinds, ["mobile-devices-list"])
        kinds = await mobileRunTooLarge()
        XCTAssertEqual(kinds, ["mobile-devices-list"], "it is still refused")
        try Data(#"[{"id":"1","name":"iPad"}]"#.utf8).write(to: file)
        kinds = await mobileRunTooLarge()
        XCTAssertNil(kinds)
    }

    /// The message is cut at its length limit; the stored names are not, so a name past the
    /// cut is still there after an earlier one clears.
    func testANamePastTheCutSurvivesAClearOfAnEarlierOne() async throws {
        let kinds = (1...7).map { "kind-with-a-long-name-\($0)" }
        await AttentionLog.recording(profile: profile) {
            for kind in kinds {
                BoundedFile.noteOtherRefusal(kind: kind, reason: BoundedFile.notAListReason)
            }
            ReportEngine.reportSizeRefusals(artifact: "tabs") { _ in }
        }
        XCTAssertFalse(message()?.contains(kinds[6]) == true, "the message is cut before it")
        XCTAssertEqual(
            message()?.hasSuffix("…. Collect again, or check the files in the data folder."), true,
            message() ?? "no item")
        await runReading([kinds[0]])
        XCTAssertEqual(storedKinds(), Array(kinds.dropFirst()))
        await runReading(Array(kinds[1...5]))
        XCTAssertEqual(storedKinds(), [kinds[6]])
        XCTAssertTrue(message()?.contains(kinds[6]) == true, "\(message() ?? "no item")")
        await runReading([kinds[6]])
        XCTAssertNil(message(), "\(message() ?? "")")
    }

    /// A status file as another Mac, or an earlier build (no `kinds`), may leave it.
    private func plantItem(
        _ message: String, code: String = "snapshotNotRead", kinds: [String]? = nil
    ) throws {
        var item: [String: Any] = [
            "code": code, "count": 1, "first_seen": "2026-12-23T16:47:17Z",
            "last_seen": "2026-12-23T16:47:17Z", "message": message, "profile": profile,
        ]
        item["kinds"] = kinds
        let payload: [String: Any] = [
            "attention": [item], "attention_at": 1798044437.5694242,
            "label": "com.github.tonyyo11.jamf-reports-community.manual-collect",
        ]
        let workspace = try XCTUnwrap(ProfileService.workspaceURL(for: profile))
        try JSONSerialization.data(withJSONObject: payload).write(
            to: workspace.appendingPathComponent(
                "automation/\(WorkspaceStore.appCollectRunLabel)_status.json"))
    }

    /// The status file can be another Mac's: the words of its custom EA item hide no other kind.
    func testAStoredCustomEAItemHidesOnlyTheAttributeKinds() async throws {
        try plantItem(
            "computers ea-results snapshot unreadable", code: "eaSnapshotUnreadable")
        await AttentionLog.recording(profile: profile) {
            for kind in ["computers", "ea-results"] {
                BoundedFile.noteOtherRefusal(kind: kind, reason: BoundedFile.notAListReason)
            }
            ReportEngine.reportSizeRefusals(artifact: "tabs") { _ in }
        }
        XCTAssertEqual(storedKinds(), ["computers"])
    }

    func testStoredNamesThatAreNotKindNamesAreNotListedAgain() async throws {
        let junk = [
            "see https://example.test", "a/b", "a:b", "", String(repeating: "k", count: 200),
            "a\nb",
        ]
        try plantItem(
            "Not read, so left out of reports: computers.", kinds: junk + ["computers", "groups"])
        await runReading(["computers"])
        XCTAssertEqual(storedKinds(), ["groups"])
    }

    func testStoredNamesThatAreNotKindNamesGoEvenWhenNothingElseChanges() async throws {
        try plantItem(
            "Not read, so left out of reports: computers.",
            kinds: ["see https://example.test", "groups"])
        await runReading([])
        XCTAssertEqual(storedKinds(), ["groups"])
    }

    /// What the app itself names a refused file with stays listed: a hand-named file's name can
    /// hold a space, and a long one is cut.
    func testANameTheAppItselfStoresStaysListed() async throws {
        let cut = String(repeating: "k", count: 59) + "…"
        await AttentionLog.recording(profile: profile) {
            for kind in ["ea results", cut] {
                BoundedFile.noteOtherRefusal(kind: kind, reason: BoundedFile.notAListReason)
            }
            ReportEngine.reportSizeRefusals(artifact: "tabs") { _ in }
        }
        await runReading([])
        XCTAssertEqual(storedKinds(), ["ea results", cut])
    }

    func testStoredNamesAreCapped() async throws {
        let many = (1...150).map { String(format: "kind-%03d", $0) }
        try plantItem("Not read, so left out of reports: kind-001.", kinds: many)
        await runReading([many[0]])
        XCTAssertEqual(storedKinds()?.count, 99)
    }

    func testAnItemWrittenWithoutStoredNamesClearsByItsMessage() async throws {
        try plantItem(
            "Not read, so left out of reports: computers, groups. See the run log for why.")
        XCTAssertNil(storedKinds())
        XCTAssertNotNil(message())
        await runReading(["computers"])
        XCTAssertEqual(storedKinds(), ["groups"])
        XCTAssertEqual(
            message(), "Not read, so left out of reports: groups. Collect again, or check the "
                + "files in the data folder.")
        await runReading(["groups"])
        XCTAssertNil(message(), "\(message() ?? "")")
    }

    /// The School report clears its item as the others do: the file good again, or gone.
    func testASchoolItemIsClearedOnceASchoolReportReadsTheFileOrFindsNone() async throws {
        let kind = SchoolFleetService.userGroupsKind
        let config = Self.proConfig + "profiles:\n  jamf_school: \(profile)\n"
        func report(_ text: String, _ stamp: String) async throws {
            try saveInWorkspace(kind, text, config: config, stamp: stamp)
            _ = try await CLIBridge().schoolGenerate(profile: profile, onLine: { _ in })
        }
        try await report("{}", "20261220T080000")
        XCTAssertTrue(message()?.contains(kind) == true, "\(message() ?? "no item")")
        try await report("[]", "20261221T080000")
        XCTAssertNil(message(), "\(message() ?? "")")
        try await report("{}", "20261222T080000")
        XCTAssertTrue(message()?.contains(kind) == true, "\(message() ?? "no item")")
        let workspace = try XCTUnwrap(ProfileService.workspaceURL(for: profile))
        try FileManager.default.removeItem(
            at: workspace.appendingPathComponent("jamf-cli-data/\(kind)"))
        _ = try await CLIBridge().schoolGenerate(profile: profile, onLine: { _ in })
        XCTAssertNil(message(), "\(message() ?? "")")
        // A plain file where the folder belongs is not "none": it raises the item.
        try Data("x".utf8).write(to: workspace.appendingPathComponent("jamf-cli-data/\(kind)"))
        _ = try await CLIBridge().schoolGenerate(profile: profile, onLine: { _ in })
        XCTAssertTrue(message()?.contains(kind) == true, "\(message() ?? "no item")")
    }

    /// "None" needs a data folder that could be listed: a missing one answers nothing.
    func testNoneCountsOnlyUnderADataFolderThatIsThere() async throws {
        let gone = data.appendingPathComponent("unmounted", isDirectory: true)
        await AttentionLog.recording(profile: profile) {
            AttentionLog.noteNone(["computers"], in: gone)
            XCTAssertFalse(AttentionLog.wasReadable(anyOf: ["computers"]))
            AttentionLog.noteNone(["groups"], in: data)
            XCTAssertTrue(AttentionLog.wasReadable(anyOf: ["groups"]))
        }
    }

    /// An HTML run and a workbook run are separate runs: the custom EA item still speaks alone.
    func testAFileTheCustomEAItemNamesIsNotNamedTwice() async {
        func run(customEATabs: Bool) async {
            await AttentionLog.recording(profile: profile) {
                BoundedFile.resetSizeRefusals()
                if customEATabs {
                    AttentionLog.raise(.eaSnapshotUnreadable, "ea-results snapshot unreadable")
                }
                BoundedFile.noteOtherRefusal(kind: "ea-results", reason: BoundedFile.notAListReason)
                ReportEngine.reportSizeRefusals(artifact: "tabs", onLine: nil)
            }
        }
        func codes() -> [AttentionCode] { AttentionLog.openItems(profile: profile).map(\.code) }
        await run(customEATabs: false)
        XCTAssertEqual(codes(), [.snapshotNotRead])
        await run(customEATabs: true)
        XCTAssertEqual(codes(), [.eaSnapshotUnreadable])
        await run(customEATabs: false)
        XCTAssertEqual(codes(), [.eaSnapshotUnreadable])
    }

    /// An object with none of the counts the tab reads is not a read file.
    func testAnEnvStatsFileWithNoCountsKeepsItsItem() async throws {
        try save("env-stats", #""x""#)
        try await workbookRun()
        XCTAssertTrue(message()?.contains("env-stats") == true, "\(message() ?? "no item")")
        for (text, stamp) in [
            ("{}", "20261221T080000"), (#"{"foo":1}"#, "20261222T080000"),
            (#"{"policies":null}"#, "20261222T090000"),
        ] {
            try save("env-stats", text, stamp: stamp)
            try await workbookRun()
            XCTAssertTrue(
                message()?.contains("env-stats") == true, "\(text): \(message() ?? "no item")")
        }
        try save("env-stats", #"{"policies":3}"#, stamp: "20261223T080000")
        try await workbookRun()
        XCTAssertNil(message(), "\(message() ?? "")")
    }

    func testAVersionWithNoNumberIsNotReadAsAVersion() async throws {
        try save(ReportEngine.jamfProVersionKind, #"{"version":"unknown"}"#)
        let refused = try await AttentionLog.recording(profile: profile) {
            XCTAssertNil(ManagementHealth.serverVersion(dataDir: data))
            XCTAssertFalse(AttentionLog.wasReadable(anyOf: [ReportEngine.jamfProVersionKind]))
            return BoundedFile.allOtherRefusals.map(\.kind)
        }
        XCTAssertEqual(refused, [ReportEngine.jamfProVersionKind])
    }

    /// A kind read row by row says it looked and found none, so a deleted file clears its item.
    func testAKindRowThatFindsNoFileSaysSo() async throws {
        try await AttentionLog.recording(profile: profile) {
            for row in SnapshotKindRow.protect + [.patchReleaseDates] {
                _ = row.readNewest(String.self, in: data)
                XCTAssertTrue(AttentionLog.wasReadable(anyOf: [row.name]), row.name)
            }
        }
    }

    /// Two readers take the devices list: a file either of them can use is not refused.
    func testAFileEitherMobileReaderCanUseIsNotRefused() async throws {
        let inventoryOnly = #"[{"id":1,"mobileDeviceId":"1","general":{"managed":true}}]"#
        let listOnly = #"[{"id":"1","general":"x"}]"#
        for (text, expected) in [
            (inventoryOnly, []), (listOnly, []),
            (#"[{"id":1,"general":"x"}]"#, [MobileFleetService.deviceKind]),
            // Decodes as inventory rows and holds none: neither reader can use it.
            (#"[{"id":1}]"#, [MobileFleetService.deviceKind]),
            // `deviceType` and `hardware` are list fields too, so they show no other reader.
            (#"[{"id":1,"deviceType":"iOS","name":"x"}]"#, [MobileFleetService.deviceKind]),
            (#"[{"id":1,"hardware":{"model":"iPad"}}]"#, [MobileFleetService.deviceKind]),
            // Any one field no list row has is the inventory reader's.
            (#"[{"id":1,"mobileDeviceId":"1"}]"#, []),
            (#"[{"id":1,"general":{}}]"#, []),
            (#"[{"id":1,"security":{}}]"#, []),
            (#"[{"id":1,"userAndLocation":{}}]"#, []),
            (#"[{"id":1,"applications":[]}]"#, []),
        ] {
            try save(MobileFleetService.deviceKind, text)
            let refused = try await AttentionLog.recording(profile: profile) {
                _ = MobileFleetService.load(dataDir: data)
                return BoundedFile.allOtherRefusals.map(\.kind)
            }
            XCTAssertEqual(refused, expected, text)
        }
    }

    /// A list the inventory reader could use is read, also when a newer file is the one used.
    func testAListTheOtherReaderCouldUseIsMarkedRead() async throws {
        let inventoryShape = #"[{"id":1,"mobileDeviceId":"1","general":{"managed":true}}]"#
        try save(MobileFleetService.deviceKind, inventoryShape, stamp: "20261001T080000")
        try save(MobileFleetService.legacyInventoryKind, inventoryShape, stamp: "20261002T080000")
        try await AttentionLog.recording(profile: profile) {
            _ = MobileFleetService.load(dataDir: data)
            XCTAssertEqual(BoundedFile.allOtherRefusals.map(\.kind), [])
            XCTAssertTrue(AttentionLog.wasReadable(anyOf: [MobileFleetService.deviceKind]))
        }
        try await AttentionLog.recording(profile: profile) {
            let core = CoreDashboard(config: ReportConfig(), dataDir: data, workbook: Workbook())
            _ = core.normalizeMobileInventory()
            XCTAssertTrue(AttentionLog.wasReadable(anyOf: [MobileFleetService.deviceKind]))
        }
    }

    func testTheWorkbookMobileSheetsDoNotRefuseAListReadAsInventory() throws {
        try save(MobileFleetService.deviceKind,
                 #"[{"id":1,"mobileDeviceId":"1","general":{"managed":true}}]"#)
        let core = CoreDashboard(config: ReportConfig(), dataDir: data, workbook: Workbook())
        XCTAssertEqual(core.normalizeMobileInventory().count, 1)
        XCTAssertEqual(BoundedFile.allOtherRefusals.map(\.kind), [])
        try save(MobileFleetService.deviceKind, #"[{"id":1}]"#)
        // A dashboard reads each file once, so the changed one needs a new dashboard.
        let next = CoreDashboard(config: ReportConfig(), dataDir: data, workbook: Workbook())
        XCTAssertEqual(next.normalizeMobileInventory().count, 0)
        XCTAssertEqual(
            BoundedFile.allOtherRefusals.map(\.kind), [MobileFleetService.deviceKind])

        BoundedFile.resetSizeRefusals()
        try save(MobileFleetService.deviceKind, #"[{"id":1,"deviceType":"iOS","name":"x"}]"#)
        let damaged = CoreDashboard(config: ReportConfig(), dataDir: data, workbook: Workbook())
        _ = damaged.normalizeMobileInventory()
        XCTAssertEqual(
            BoundedFile.allOtherRefusals.map(\.kind), [MobileFleetService.deviceKind])
    }

    /// A screen logs an unusable folder once; after a workspace switch the next workspace's
    /// same problem gets its own line.
    @MainActor
    func testTheNextWorkspacesUnusableFolderIsLoggedAfterASwitch() throws {
        let kind = "switch\(UUID().uuidString.prefix(8))".lowercased()
        let line = "\(kind): the snapshot folder is a link, a plain file or cannot be listed, "
            + "so no snapshot of it is read"
        func unusableData(_ name: String) throws -> URL {
            let folder = root.appendingPathComponent(name, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data().write(to: folder.appendingPathComponent(kind))
            return folder
        }
        func logged() -> Int {
            LogBuffer.shared.snapshot(minLevel: .error, limit: 2000)
                .filter { $0.message == line }.count
        }
        let first = try unusableData("first")
        let second = try unusableData("second")
        let store = WorkspaceStore(demoMode: true)
        XCTAssertNil(CoreDashboard.newestSnapshot(names: [kind], dataDir: first))
        XCTAssertNil(CoreDashboard.newestSnapshot(names: [kind], dataDir: second))
        XCTAssertEqual(logged(), 1, "set up: one line for the process")
        store.profile = "another-workspace"
        XCTAssertNil(CoreDashboard.newestSnapshot(names: [kind], dataDir: second))
        XCTAssertEqual(logged(), 2)
    }

    /// The kept item holds no name with a colon, so a file that has one is stored without it:
    /// the item stays while a later run has not read that file.
    func testATooLargeFileWithAColonInItsNameStaysTooLarge() async throws {
        let folder = data.appendingPathComponent("odd", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("odd:name_20261220T080000.json")
        try Data(count: 2).write(to: file)
        await AttentionLog.recording(profile: profile) {
            XCTAssertNil(BoundedFile.readSnapshotLogged(file, limit: 1))
            ReportEngine.reportSizeRefusals(artifact: "tabs") { _ in }
        }
        await runReading([])
        XCTAssertEqual(
            AttentionLog.openItems(profile: profile)
                .first { $0.code == .snapshotTooLarge }?.kinds,
            ["odd-name"])
    }
}
