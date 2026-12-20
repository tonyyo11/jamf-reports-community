import XCTest
@testable import JamfReports

/// The three per-Mac section kinds: what reaches disk, the save path, the six Management Health
/// findings and the three summary counts. Every Mac is invented; the fixtures' values are
/// synthetic.
@MainActor
final class MacSectionFindingsTests: XCTestCase {
    nonisolated(unsafe) private var root: URL!
    private let ws = "macsections"
    private let stamp = "20261213T090000"
    /// 2026-12-13 12:00 local, the day the fixtures' dates were set against.
    private let now: Date = {
        var parts = DateComponents()
        (parts.year, parts.month, parts.day, parts.hour) = (2026, 12, 13, 12)
        return Calendar.current.date(from: parts) ?? Date(timeIntervalSince1970: 1_797_163_200)
    }()

    override func setUpWithError() throws {
        try super.setUpWithError()
        root = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("JRC-MacSections-\(UUID().uuidString)", isDirectory: true)
        let workspaces = root.appendingPathComponent("Jamf-Reports", isDirectory: true)
        try FileManager.default.createDirectory(
            at: workspaces.appendingPathComponent(ws, isDirectory: true),
            withIntermediateDirectories: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", workspaces.path, 1)
        addTeardownBlock { unsetenv("JRC_TEST_WORKSPACES_ROOT") }
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
        try super.tearDownWithError()
    }

    // MARK: - Helpers

    private static let fixtureNames = [
        ReportEngine.computerCertificatesKind: "computer-certificates-list.json",
        ReportEngine.computerLocalAccountsKind: "computer-local-accounts-list.json",
        ReportEngine.computerStorageKind: "computer-storage-list.json",
    ]

    private func fixture(_ kind: String) throws -> Data {
        try Data(contentsOf: TestFixtures.dir(
            "computer-sections/\(try XCTUnwrap(Self.fixtureNames[kind]))"))
    }

    private func reduced(_ kind: String) throws -> [[String: Any]] {
        let data = try XCTUnwrap(MacSectionReduction.reduce(kind: kind, payload: fixture(kind)))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
    }

    private func reduce(_ kind: String, _ json: String) -> [[String: Any]]? {
        MacSectionReduction.reduce(kind: kind, payload: Data(json.utf8)).flatMap {
            try? JSONSerialization.jsonObject(with: $0) as? [[String: Any]]
        }
    }

    private func assertNothingDropped(_ text: String, file: StaticString = #filePath,
                                      line: UInt = #line) {
        XCTAssertFalse(text.contains("synthetic"), text, file: file, line: line)
        for key in ["commonName", "subjectName", "username", "serialNumber", "sha1Fingerprint",
                    "issuedDate", "fullName", "uid", "homeDirectory", "userGuid", "password",
                    "azure", "disks", "partitionType", "model", "revision", "device", "name",
                    "fileVault2State", "lvmManaged"] {
            XCTAssertFalse(text.lowercased().contains(key.lowercased()),
                           "\(key) reached disk: \(text)", file: file, line: line)
        }
    }

    private var dataDir: URL { get throws { try WorkspacePaths.dataDir(for: ws) } }

    private func land(_ kind: String, _ data: Data, stamp: String? = nil) throws {
        let folder = try dataDir.appendingPathComponent(kind, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try data.write(to: folder.appendingPathComponent("\(kind)_\(stamp ?? self.stamp).json"))
    }

    /// The fixture as the collect saves it.
    private func landReduced(_ kind: String) throws {
        let saved = MacSectionReduction.reduce(kind: kind, payload: try fixture(kind))
        try land(kind, try XCTUnwrap(saved))
    }

    /// Five managed Macs, IDs 1 to 5, the fixtures' IDs.
    private func landComputers() throws {
        let rows: [[String: Any]] = (1...5).map { id in
            let general: [String: Any] = [
                "name": "Mac-\(id)", "managed": true, "remoteManagement": ["managed": true],
                "lastCheckIn": "2026-12-12T12:00:00Z", "reportDate": "2026-12-12T12:00:00Z",
            ]
            return ["id": String(id), "general": general,
                    "hardware": ["serialNumber": "SER\(id)"],
                    "operatingSystem": ["version": "26.0"]]
        }
        try land("computers", JSONSerialization.data(withJSONObject: rows))
    }

    private func record(_ id: String, managed: Bool = true) -> DeviceInventoryRecord {
        var record = DeviceInventoryRecord.empty(id: "rec-\(id)", source: "t")
        record.jamfID = id
        record.managedState = managed ? "Managed" : "Unmanaged"
        return record
    }

    private func health(
        _ records: [DeviceInventoryRecord], _ sections: MacSectionFacts,
        levels: ManagementHealth.DiskLevels = .defaults
    ) -> ManagementHealth {
        ManagementHealth(records: records, rule: StaleRule(days: 30), warningDays: 90, now: now,
                         sections: sections, diskLevels: levels)
    }

    private func ids(_ figure: ManagementHealth.Figure?) -> [String] {
        (figure?.records ?? []).compactMap(\.jamfID).sorted()
    }

    // MARK: - Reduction

    func testCertificatesKeepOnlyTheirDatesAndStatuses() throws {
        let rows = try reduced(ReportEngine.computerCertificatesKind)
        XCTAssertEqual(rows.map { $0["id"] as? String }, ["1", "2", "3", "4", "5"])
        XCTAssertEqual(Set(rows[0].keys), ["id", "certificates"])
        let certs = try XCTUnwrap(rows[0]["certificates"] as? [[String: Any]])
        XCTAssertEqual(certs.count, 8)
        XCTAssertEqual(Set(certs[4].keys),
                       ["expirationDate", "identity", "lifecycleStatus", "certificateStatus"])
        XCTAssertEqual(certs[4]["expirationDate"] as? String, "2026-10-01T09:00:00Z")
        XCTAssertEqual(certs[4]["identity"] as? Bool, true)
        assertNothingDropped(String(decoding: try JSONSerialization.data(
            withJSONObject: rows), as: UTF8.self))
    }

    func testACertificateDateWithTextAfterItOrAnIdentityOfAnotherTypeIsLeftOut() {
        let rows = reduce(ReportEngine.computerCertificatesKind, """
            [{"id":"1","certificates":[{"expirationDate":"2027-01-01T00:00:00Z junk",
              "identity":1,"lifecycleStatus":"ACTIVE"}]}]
            """)
        let cert = (rows?.first?["certificates"] as? [[String: Any]])?.first
        XCTAssertEqual(cert?.keys.sorted(), ["lifecycleStatus"])
    }

    func testLocalAccountsKeepOnlyCounts() throws {
        let rows = try reduced(ReportEngine.computerLocalAccountsKind)
        XCTAssertEqual(Set(rows[0].keys), ["id", "accounts", "admins",
                                          "adminsWithoutFileVault"])
        XCTAssertEqual(rows[0]["admins"] as? Int, 2)
        XCTAssertEqual(rows[0]["adminsWithoutFileVault"] as? Int, 1)
        XCTAssertEqual(rows[1]["admins"] as? Int, 1)
        XCTAssertEqual(rows[1]["adminsWithoutFileVault"] as? Int, 0)
        assertNothingDropped(String(decoding: try JSONSerialization.data(
            withJSONObject: rows), as: UTF8.self))
    }

    func testAccountCountsNeedABooleanAdminAndFileVaultCountNeedsEveryAdminsValue() {
        let kind = ReportEngine.computerLocalAccountsKind
        let notBool = reduce(
            kind, #"[{"id":"1","localUserAccounts":[{"admin":true},{"admin":1}]}]"#)
        XCTAssertEqual(notBool?.first?.keys.sorted(), ["id"], "no counts, never zero")
        let noFileVault = reduce(kind, """
            [{"id":"1","localUserAccounts":[{"admin":true,"fileVault2Enabled":true},
              {"admin":true},{"admin":false}]}]
            """)
        XCTAssertEqual(noFileVault?.first?["admins"] as? Int, 2)
        XCTAssertEqual(noFileVault?.first?["accounts"] as? Int, 3)
        XCTAssertNil(noFileVault?.first?["adminsWithoutFileVault"])
    }

    func testStorageKeepsTheBootDriveOnly() throws {
        let rows = try reduced(ReportEngine.computerStorageKind)
        XCTAssertEqual(Set(rows[0].keys), ["id", "bootDriveAvailableSpaceMegabytes",
                                          "bootPartitionSizeMegabytes", "bootPercentUsed"])
        XCTAssertEqual(rows[0]["bootPercentUsed"] as? Int, 79)
        XCTAssertEqual(rows[0]["bootPartitionSizeMegabytes"] as? Int, 500_000)
        XCTAssertNil(rows[4]["bootPercentUsed"], "null is left out, never 0")
        XCTAssertEqual(rows[4]["bootDriveAvailableSpaceMegabytes"] as? Int, 25_000)
        assertNothingDropped(String(decoding: try JSONSerialization.data(
            withJSONObject: rows), as: UTF8.self))
    }

    func testANullSectionOrTheEmptyStorageOfTheTestServerSavesTheIDsOnly() {
        let certs = reduce(ReportEngine.computerCertificatesKind,
                           #"[{"id":"7","udid":"u","certificates":null}]"#)
        XCTAssertEqual(certs?.first?.keys.sorted(), ["id"])
        let storage = reduce(ReportEngine.computerStorageKind, """
            [{"id":"7","storage":{"bootDriveAvailableSpaceMegabytes":null,"disks":[]}}]
            """)
        XCTAssertEqual(storage?.first?.keys.sorted(), ["id"])
        XCTAssertEqual(reduce(ReportEngine.computerStorageKind, "[]")?.count, 0)
    }

    func testAWrongShapeIsNotSavedAndWarns() throws {
        let store = StateFileStore(directory: try dataDir.appendingPathComponent("state"))
        for payload in [#"[1]"#, #"[{"udid":"u"}]"#, #"{"id":"1"}"#] {
            for kind in ReportEngine.inventorySectionKinds {
                let lines = LockedLines()
                let result = try ReportEngine.saveCollectedPayload(
                    kind: kind, data: Data(payload.utf8),
                    outcome: ReportEngine.CollectOutcome(kind: kind, exitCode: 0),
                    isPartialFailure: false, dataDir: try dataDir, recordManifest: false,
                    stateStore: store, collectStart: now, onLine: { lines.append($0.text) })
                XCTAssertFalse(result.saved, "\(kind) \(payload)")
                XCTAssertTrue(lines.all.contains("[warn] \(kind): unexpected payload shape — "
                                                 + "snapshot not saved"), "\(lines.all)")
                XCTAssertNotNil(store.failures(report: kind))
            }
        }
        XCTAssertNil(FileManager.newestJSONFile(in: try dataDir.appendingPathComponent(
            ReportEngine.computerStorageKind)))
    }

    // MARK: - Registration and the save path

    func testTheMatrixRegistersTheThreeKindsAfterComputers() throws {
        let matrix = ReportEngine.collectCommandMatrix(profile: "p", staleDays: 30)
        let index = try XCTUnwrap(matrix.firstIndex { $0.kind == "computers" })
        XCTAssertEqual(matrix[(index + 1)...(index + 3)].map(\.kind), [
            ReportEngine.computerCertificatesKind, ReportEngine.computerLocalAccountsKind,
            ReportEngine.computerStorageKind])
        XCTAssertEqual(matrix[index + 2].args.dropFirst(2).joined(separator: " "),
                       "pro computers list --section LOCAL_USER_ACCOUNTS --output json")
        for kind in ReportEngine.inventorySectionKinds {
            XCTAssertEqual(CollectionTier.tier(forReport: kind), .scan, kind)
            XCTAssertEqual(ReportEngine.sourceSides[kind], .mac, kind)
            XCTAssertTrue(ReportEngine.knownCollectKinds.contains(kind), kind)
            XCTAssertNotNil(ReportEngine.jamfCLISkip(kind, installed: "1.37.0"), kind)
            XCTAssertNil(ReportEngine.jamfCLISkip(kind, installed: "1.38.0"), kind)
            XCTAssertFalse(ReportEngine.serverHealthKinds.contains(kind), kind)
        }
    }

    /// The real save path: a stub jamf-cli prints the captured payloads, the scan collect reduces
    /// them, and no dropped field reaches a saved file, though `keep_account_names` is on.
    func testTheScanCollectSavesOnlyTheReducedSections() async throws {
        let workspace = try XCTUnwrap(ProfileService.workspaceURL(for: ws))
        try "jamf_cli:\n  profile: \"\(ws)\"\n  keep_account_names: true\n".write(
            to: workspace.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
        let dir = TestFixtures.dir("computer-sections").path
        let stub = root.appendingPathComponent("stub-cli")
        try """
        #!/bin/sh
        [ "$1 $2" = "config list" ] && { printf '%s' '[{"name":"\(ws)"}]'; exit 0; }
        case "$*" in
          --version) echo "jamf-cli version 1.38.0"; exit 0 ;;
          *"--section CERTIFICATES "*) cat '\(dir)/computer-certificates-list.json' ;;
          *"--section LOCAL_USER_ACCOUNTS "*) cat '\(dir)/computer-local-accounts-list.json' ;;
          *"--section STORAGE "*) cat '\(dir)/computer-storage-list.json' ;;
          # The computers list keeps its username when keep_account_names is on, which proves
          # the flag reached this collect and the sections were reduced regardless.
          *"pro computers list "*)
            printf '%s' '[{"id":"5","userAndLocation":{"username":"synthetic-user"}}]' ;;
          *) printf '[]' ;;
        esac
        """.write(to: stub, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stub.path)
        let lines = LockedLines()
        _ = try? await ReportEngine.collect(
            workspace: WorkspaceID(validating: ws), profile: ws,
            workspacePaths: WorkspacePaths.self, tiers: [.inventory, .scan], force: true,
            authConfirmationProbe: { _, _ in false }, locateJamfCLI: { stub },
            refreshSOFA: { _ in (.empty, []) }, onLine: { lines.append($0.text) })
        for kind in ReportEngine.inventorySectionKinds {
            let file = try XCTUnwrap(FileManager.newestJSONFile(
                in: try dataDir.appendingPathComponent(kind)), "\(kind): \(lines.all)")
            XCTAssertTrue(try String(contentsOf: file, encoding: .utf8).contains(#""id":"5""#))
        }
        let computers = try XCTUnwrap(FileManager.newestJSONFile(
            in: try dataDir.appendingPathComponent("computers")), "\(lines.all)")
        XCTAssertTrue(try String(contentsOf: computers, encoding: .utf8).contains("synthetic-user"))
        // Every file the collect wrote anywhere in the workspace, except the computers list.
        let written = FileManager.default.enumerator(
            at: workspace, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? []
        for file in written where !file.hasDirectoryPath
            && !file.path.contains("/computers/") && file.pathExtension != "yaml" {
            guard let text = try? String(contentsOf: file, encoding: .utf8) else { continue }
            XCTAssertFalse(text.contains("synthetic"), "\(file.lastPathComponent): \(text)")
        }
        for kind in ReportEngine.inventorySectionKinds {
            for file in try FileManager.default.contentsOfDirectory(
                at: try dataDir.appendingPathComponent(kind, isDirectory: true),
                includingPropertiesForKeys: nil) {
                assertNothingDropped(try String(contentsOf: file, encoding: .utf8))
            }
        }
        XCTAssertFalse(lines.all.joined().contains("synthetic"))
    }

    // MARK: - Loader

    func testTheLoaderJoinsByComputerIDAndDerivesAMissingPercent() throws {
        for kind in ReportEngine.inventorySectionKinds { try landReduced(kind) }
        let facts = MacSectionFacts.load(dataDir: try dataDir, now: now)
        XCTAssertEqual(facts.certificates["1"]?.identityExpiries.min(),
                       ISO8601Time.parse("2026-10-01T09:00:00Z"))
        XCTAssertEqual(facts.accounts["1"], .init(admins: 2, adminsWithoutFileVault: 1))
        XCTAssertEqual(facts.bootPercentUsed["4"], 90)
        XCTAssertEqual(try XCTUnwrap(facts.bootPercentUsed["5"]), 95, accuracy: 0.001)
        XCTAssertEqual(MacSectionFacts.load(dataDir: nil), .empty)
        XCTAssertTrue(facts.unreadableKinds.isEmpty)
    }

    func testAKindWithNoSnapshotIsNotNamedUnreadable() throws {
        try land(ReportEngine.computerStorageKind, Data(#"[{"id":"1","bootPercentUsed":50}]"#.utf8))
        XCTAssertTrue(MacSectionFacts.load(dataDir: try dataDir, now: now).unreadableKinds.isEmpty)
    }

    func testAStampFarAheadOrAnUnreadableFileReadsAsNotCollected() throws {
        try land(ReportEngine.computerLocalAccountsKind,
                 Data(#"[{"id":"1","admins":2}]"#.utf8), stamp: "20300101T000000")
        try land(ReportEngine.computerStorageKind, Data("not json".utf8))
        let facts = MacSectionFacts.load(dataDir: try dataDir, now: now)
        XCTAssertTrue(facts.accounts.isEmpty)
        XCTAssertTrue(facts.bootPercentUsed.isEmpty)
        XCTAssertEqual(facts.unreadableKinds, ["local accounts", "storage"])
    }

    func testTheCardSaysWhichSnapshotsCouldNotBeRead() {
        var sections = MacSectionFacts()
        sections.bootPercentUsed = ["1": 50]
        sections.unreadableKinds = ["certificates"]
        let card = ManagementCard.build(
            health: health([record("1")], sections), tokens: .unreadable)
        XCTAssertEqual(card?.inventoryNote?.hasSuffix("certificates"), true)
    }

    /// Management health reads every Mac's record, so its rows open the list with unmanaged
    /// Macs included.
    func testAManagementFindingOpensTheListWithUnmanagedMacsIncluded() throws {
        var sections = MacSectionFacts()
        sections.bootPercentUsed = ["1": 89.6]
        let card = try XCTUnwrap(ManagementCard.build(
            health: health([record("1")], sections), tokens: .unreadable))
        let links = (card.gaps + card.warnings).compactMap(\.opens)
        XCTAssertFalse(links.isEmpty)
        XCTAssertTrue(links.allSatisfy(\.listsWholeFleet))
    }

    func testABootVolumeBesideItsLevelNeverRoundsUpToIt() {
        var sections = MacSectionFacts()
        sections.bootPercentUsed = ["1": 89.6]
        let rows = ManagementReport.detailRows(health([record("1")], sections), now: now)
        XCTAssertEqual(rows.first { $0.finding == .bootVolumeWarning }?.value, "89.6% used")
    }

    // MARK: - Findings

    func testIdentityCertificatesExpiredExpiringBeyondAndUnknown() {
        func certs(_ days: [Double], unknown: Bool = false) -> MacSectionFacts.Certificates {
            .init(identityExpiries: days.map { now.addingTimeInterval($0 * 86_400) },
                  identityUnknown: unknown)
        }
        var sections = MacSectionFacts()
        sections.certificates = [
            "1": certs([-1, 30]), "2": certs([10]), "3": certs([90.5]),
            "4": certs([], unknown: true),
            "5": certs([-2], unknown: true), "6": certs([]), "7": certs([89.9]),
        ]
        let result = health((1...8).map { record(String($0)) }, sections)
        XCTAssertEqual(ids(result.figures[.identityCertExpired]), ["1", "5"])
        XCTAssertEqual(ids(result.figures[.identityCertExpiring]), ["2", "7"],
                       "inside 90 days, never also expired")
        // 4 could not be dated and has nothing expired or expiring; 8 was not reported.
        XCTAssertEqual(result.figures[.identityCertExpired]?.evaluated, 6)
        XCTAssertEqual(result.figures[.identityCertExpiring]?.evaluated, 6)
        XCTAssertEqual(ManagementHealth.Finding.identityCertExpired.kind, .gap)
        XCTAssertEqual(ManagementHealth.Finding.identityCertExpiring.kind, .warning)
    }

    func testAdminCountsOneVersusTwoAndFileVault() {
        var sections = MacSectionFacts()
        sections.accounts = [
            "1": .init(admins: 1, adminsWithoutFileVault: 0),
            "2": .init(admins: 2, adminsWithoutFileVault: 1),
            "3": .init(admins: 3, adminsWithoutFileVault: nil),
        ]
        let result = health((1...4).map { record(String($0)) }, sections)
        XCTAssertEqual(ids(result.figures[.multipleLocalAdmins]), ["2", "3"])
        XCTAssertEqual(result.figures[.multipleLocalAdmins]?.evaluated, 3)
        XCTAssertEqual(ids(result.figures[.adminWithoutFileVault]), ["2"])
        XCTAssertEqual(result.figures[.adminWithoutFileVault]?.evaluated, 2)
        XCTAssertEqual(ManagementHealth.Finding.multipleLocalAdmins.kind, .neutral)
        XCTAssertEqual(ManagementHealth.Finding.adminWithoutFileVault.kind, .warning)
        XCTAssertFalse(result.needsAttention(record("3")), "a neutral count is no reason")
        XCTAssertTrue(result.needsAttention(record("2")))
    }

    func testBootVolumeLevelsAtTheirBoundaries() {
        var sections = MacSectionFacts()
        sections.bootPercentUsed = ["1": 79, "2": 80, "3": 89, "4": 90, "5": 79.99]
        let records = (1...6).map { record(String($0)) } + [record("7", managed: false)]
        sections.bootPercentUsed["7"] = 99
        let result = health(records, sections)
        XCTAssertEqual(ids(result.figures[.bootVolumeWarning]), ["2", "3"])
        XCTAssertEqual(ids(result.figures[.bootVolumeCritical]), ["4"])
        XCTAssertEqual(result.figures[.bootVolumeWarning]?.evaluated, 5,
                       "6 was not reported and 7 is unmanaged")
        let configured = health(records, sections, levels: .init(warning: 70, critical: 85))
        XCTAssertEqual(ids(configured.figures[.bootVolumeWarning]), ["1", "2", "5"])
        XCTAssertEqual(ids(configured.figures[.bootVolumeCritical]), ["3", "4"])
    }

    func testNoSectionMeansNoFigureNeverZero() {
        let result = health([record("1")], .empty)
        for finding in [ManagementHealth.Finding.identityCertExpired, .identityCertExpiring,
                        .multipleLocalAdmins, .adminWithoutFileVault, .bootVolumeWarning,
                        .bootVolumeCritical] {
            XCTAssertNil(result.figures[finding], "\(finding)")
        }
        XCTAssertFalse(result.judgedAnything)
    }

    func testDetailRowsPrintTheValueEachMacWasJudgedBy() {
        var sections = MacSectionFacts()
        let expiry = now.addingTimeInterval(10 * 86_400)
        sections.certificates = ["1": .init(identityExpiries: [expiry], identityUnknown: false)]
        sections.accounts = ["1": .init(admins: 3, adminsWithoutFileVault: 2)]
        sections.bootPercentUsed = ["1": 91]
        let rows = ManagementReport.detailRows(health([record("1")], sections), now: now)
        func row(_ finding: ManagementHealth.Finding) -> ManagementReport.DetailRow? {
            rows.first { $0.finding == finding }
        }
        XCTAssertEqual(row(.identityCertExpiring)?.value, CoreDashboard.dayText(expiry))
        XCTAssertEqual(row(.identityCertExpiring)?.days, 10)
        XCTAssertEqual(row(.adminWithoutFileVault)?.value, "2 admins")
        XCTAssertEqual(row(.bootVolumeCritical)?.value, "91% used")
        XCTAssertNil(row(.multipleLocalAdmins), "neutral findings list no Mac")
    }

    // MARK: - One figure on every surface

    private let proYAML = "profiles:\n  jamf_pro: macsections\n"

    private func writeMDMSummary() throws {
        let dir = try WorkspacePaths.summariesDir(for: ws)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let base = DailySummary(
            date: day, totalDevices: 5, fileVaultPct: nil, compliancePct: nil, staleCount: nil,
            osCurrentPct: nil, crowdstrikePct: nil, patchPct: nil, source: "jamf-cli")
        ReportEngine.writeSummaryFile(
            base, to: dir.appendingPathComponent("summary_\(day).json"), onLine: nil)
    }

    private var day: String { SummaryJSONParser.dateFormatter.string(from: now) }

    private func finalizedSummary(
        yaml: String? = nil, landed: Set<String> = ["computers"]
    ) throws -> DailySummary {
        try writeMDMSummary()
        let config = try ConfigLoader.loadFromString(yaml ?? proYAML)
        let environment = EnvironmentProfiles.resolve(config: config, workspace: ws)
        ReportEngine.finalizeEnvironmentSummary(
            summariesDir: try WorkspacePaths.summariesDir(for: ws), dataDir: try dataDir,
            environment: environment, workspace: try WorkspaceID(validating: ws),
            landed: [.jamfPro: landed], day: now,
            thresholds: config.thresholds ?? ThresholdsConfig(), scopeKeys: nil,
            onLine: { _ in })
        let file = try WorkspacePaths.summariesDir(for: ws)
            .appendingPathComponent("summary_\(day).json")
        return try SummaryJSONParser.decode(Data(contentsOf: file))
    }

    private func workbookRows(yaml: String = "") throws -> [[Int: String]] {
        let dash = CoreDashboard(
            config: try ConfigLoader.loadFromString(yaml), dataDir: try dataDir,
            workbook: Workbook(), now: now)
        try dash.writeManagementHealth()
        let cells = try XCTUnwrap(dash.workbook.sheet(named: "Management Health")?.dedupedCells)
        return Dictionary(grouping: cells, by: \.row).sorted { $0.key < $1.key }.map { row in
            Dictionary(uniqueKeysWithValues: row.value.map { cell -> (Int, String) in
                switch cell.value {
                case .string(let text): (cell.col, text)
                case .int(let number): (cell.col, String(number))
                default: (cell.col, "")
                }
            })
        }
    }

    private func devicesMarked(
        levels: ManagementHealth.DiskLevels = .defaults
    ) throws -> [ManagementHealth.Finding: Int] {
        let source = FleetDeviceStore.Source(
            workspace: ws, demoMode: false, school: false, protect: false)
        let facts = FleetDeviceStore.readFacts(source: source, stamps: [:])
        let rules = DeviceRules(
            staleRule: StaleRule(days: 30), contactGapDays: 14, securityPolicy: .default,
            certWarningDays: 90, diskLevels: levels, securityAgent: nil)
        var marked: [ManagementHealth.Finding: Int] = [:]
        for device in FleetDeviceStore.derive(facts, rules: rules) {
            for finding in device.managementFindings { marked[finding, default: 0] += 1 }
        }
        return marked
    }

    func testTheSummaryCountsEqualTheDevicesListAndTheWorkbook() throws {
        try landComputers()
        for kind in ReportEngine.inventorySectionKinds { try landReduced(kind) }
        let summary = try finalizedSummary()
        XCTAssertEqual(summary.macsIdentityCertExpiringCount, 1)
        XCTAssertEqual(summary.macsMultipleAdminsCount, 2)
        XCTAssertEqual(summary.macsLowDiskCount, 4)
        XCTAssertTrue(summary.numbersAreInRange)

        let marked = try devicesMarked()
        XCTAssertEqual(marked[.identityCertExpiring], summary.macsIdentityCertExpiringCount)
        XCTAssertEqual(marked[.multipleLocalAdmins], summary.macsMultipleAdminsCount)
        XCTAssertEqual((marked[.bootVolumeWarning] ?? 0) + (marked[.bootVolumeCritical] ?? 0),
                       summary.macsLowDiskCount)
        XCTAssertEqual(marked[.identityCertExpired], 1)
        XCTAssertEqual(marked[.adminWithoutFileVault], 2)

        let rows = try workbookRows()
        func figure(_ title: String) -> Int? {
            rows.first { $0[0] == title }?[1].flatMap(Int.init)
        }
        XCTAssertEqual(figure("Identity certificate expiring"),
                       summary.macsIdentityCertExpiringCount)
        XCTAssertEqual(figure("More than one local admin"), summary.macsMultipleAdminsCount)
        XCTAssertEqual((figure("Boot volume at warning") ?? 0)
                       + (figure("Boot volume at critical") ?? 0), summary.macsLowDiskCount)
        XCTAssertEqual(figure("Identity certificate expired"), 1)
        let expired = rows.first { $0[0] == "Mac-1" && $0[2] == "Identity certificate expired" }
        XCTAssertEqual(expired?[3], CoreDashboard.dayText(
            try XCTUnwrap(ISO8601Time.parse("2026-10-01T09:00:00Z"))))
    }

    /// In demo mode a Health Audit row opens the Macs it counted: each section finding's
    /// count on the card equals the demo Devices screen's marked Macs.
    func testTheDemoCardCountsEqualTheDemoDevices() throws {
        let card = try XCTUnwrap(DemoData.managementCard)
        let source = FleetDeviceStore.Source(
            workspace: DemoData.org.profile, demoMode: true, school: false, protect: false)
        let rules = DeviceRules(
            staleRule: StaleRule(days: 30), contactGapDays: 14, securityPolicy: .default,
            certWarningDays: 90, diskLevels: .defaults, securityAgent: nil)
        var marked: [String: Int] = [:]
        for device in FleetDeviceStore.derive(
            FleetDeviceStore.readFacts(source: source, stamps: [:]), rules: rules) {
            for finding in device.managementFindings {
                marked["finding.\(finding.rawValue)", default: 0] += 1
            }
        }
        let findings: [ManagementHealth.Finding] = [
            .identityCertExpiring, .multipleLocalAdmins, .adminWithoutFileVault,
            .bootVolumeWarning, .bootVolumeCritical]
        for finding in findings {
            let id = "finding.\(finding.rawValue)"
            let row = try XCTUnwrap((card.gaps + card.warnings + card.counts).first { $0.id == id },
                                    id)
            let counted = Int(row.value.prefix { $0.isNumber })
            XCTAssertEqual(counted, marked[id] ?? 0, id)
            XCTAssertGreaterThan(counted ?? 0, 0, id)
        }
    }

    func testConfiguredDiskLevelsReachEverySurface() throws {
        try landComputers()
        for kind in ReportEngine.inventorySectionKinds { try landReduced(kind) }
        let levels = "thresholds:\n  warning_disk_percent: 70\n  critical_disk_percent: 85\n"
        let summary = try finalizedSummary(yaml: proYAML + levels)
        XCTAssertEqual(summary.macsLowDiskCount, 5, "79% is over a 70% warning")
        let marked = try devicesMarked(levels: .init(warning: 70, critical: 85))
        // 79% and 80% are at warning; 89%, 90% and the derived 95% are at critical.
        XCTAssertEqual(marked[.bootVolumeWarning], 2)
        XCTAssertEqual(marked[.bootVolumeCritical], 3)
        let rows = try workbookRows(yaml: levels)
        XCTAssertEqual(rows.first { $0[0] == "Boot volume at warning" }?[1], "2")
        XCTAssertEqual(rows.first { $0[0] == "Boot volume at critical" }?[1], "3")
    }

    /// A `computers` snapshot that did not land this run and is past `max_cache_age_hours` does
    /// not stamp today's counts; one that landed does, whatever its age.
    func testAnOldComputersSnapshotThatDidNotLandStampsNoCounts() throws {
        try landComputers()
        for kind in ReportEngine.inventorySectionKinds { try landReduced(kind) }
        let fresh = try finalizedSummary(landed: [])
        XCTAssertEqual(fresh.macsLowDiskCount, 4, "a day-old snapshot is inside the 168 hours")
        let folder = try dataDir.appendingPathComponent("computers", isDirectory: true)
        let old = folder.appendingPathComponent("computers_20261101T090000.json")
        try FileManager.default.moveItem(
            at: folder.appendingPathComponent("computers_\(stamp).json"), to: old)
        let summaries = try WorkspacePaths.summariesDir(for: ws)
        try FileManager.default.removeItem(at: summaries)
        XCTAssertNil(try finalizedSummary(landed: []).macsLowDiskCount)
        try FileManager.default.removeItem(at: summaries)
        XCTAssertEqual(try finalizedSummary(landed: ["computers"]).macsLowDiskCount, 4)
    }

    func testAKindNotCollectedAndASchoolWorkspaceWriteNoCountAndNoRow() throws {
        try landComputers()
        try landReduced(ReportEngine.computerCertificatesKind)
        let summary = try finalizedSummary()
        XCTAssertEqual(summary.macsIdentityCertExpiringCount, 1)
        XCTAssertNil(summary.macsMultipleAdminsCount, "not collected is absent, never 0")
        XCTAssertNil(summary.macsLowDiskCount)
        let titles = try workbookRows().compactMap { $0[0] }
        for absent in ["More than one local admin", "Admin without FileVault access",
                       "Boot volume at warning", "Boot volume at critical"] {
            XCTAssertFalse(titles.contains(absent), absent)
        }
        XCTAssertTrue(titles.contains("Identity certificate expiring"))

        for kind in ReportEngine.inventorySectionKinds { try landReduced(kind) }
        let school = try finalizedSummary(yaml: "profiles:\n  jamf_school: macsections\n")
        XCTAssertNil(school.macsIdentityCertExpiringCount)
        XCTAssertNil(school.macsMultipleAdminsCount)
        XCTAssertNil(school.macsLowDiskCount)
        XCTAssertNil(school.management, "a School day has no Mac shares")
    }

    /// The Jamf Pro run's summary carries the four shares the newest `computers` snapshot gives
    /// (3 of the 5 Macs user-approved here); a workspace with no Jamf Pro source writes none, the
    /// Security Cloud-only claim in the CHANGELOG.
    func testAProSummaryCarriesTheSharesAndASecurityCloudOnlyOneDoesNot() throws {
        let rows: [[String: Any]] = (1...5).map { id in
            let general: [String: Any] = [
                "name": "Mac-\(id)", "managed": true, "remoteManagement": ["managed": true],
                "lastCheckIn": "2026-12-12T12:00:00Z", "reportDate": "2026-12-12T12:00:00Z",
                "userApprovedMdm": id <= 3,
            ]
            return ["id": String(id), "general": general,
                    "hardware": ["serialNumber": "SER\(id)"],
                    "operatingSystem": ["version": "26.0"]]
        }
        try land("computers", JSONSerialization.data(withJSONObject: rows))
        let pro = try finalizedSummary()
        XCTAssertEqual(pro.management?.userApprovedMdm, MobileSummary.Share(met: 3, of: 5))
        XCTAssertEqual(pro.management?.basis, ManagementSummary.definition)
        XCTAssertNil(pro.management?.attested, "no Mac reports an attestation status")
        let securityCloud = try finalizedSummary(
            yaml: "profiles:\n  security_cloud: macsections\n")
        XCTAssertNil(securityCloud.management)
    }

    func testTheCountsSurviveARoundTripAndALaterDayFillsFromAnEarlierOne() throws {
        let measured = DailySummary(
            date: day, totalDevices: 5, fileVaultPct: nil, compliancePct: nil, staleCount: nil,
            osCurrentPct: nil, crowdstrikePct: nil, patchPct: nil, source: "jamf-cli",
            macsIdentityCertExpiringCount: 1, macsMultipleAdminsCount: 2, macsLowDiskCount: 0)
        let decoded = try SummaryJSONParser.decode(JSONEncoder().encode(measured))
        XCTAssertEqual(decoded.macsLowDiskCount, 0, "a measured zero stays zero")
        XCTAssertEqual(decoded.macsMultipleAdminsCount, 2)
        let bare = DailySummary(
            date: day, totalDevices: 5, fileVaultPct: nil, compliancePct: nil, staleCount: nil,
            osCurrentPct: nil, crowdstrikePct: nil, patchPct: nil, source: "jamf-cli")
        XCTAssertNil(try SummaryJSONParser.decode(JSONEncoder().encode(bare))
            .macsIdentityCertExpiringCount)
        XCTAssertEqual(bare.filling(from: measured).macsMultipleAdminsCount, 2)
        let negative = DailySummary(
            date: day, totalDevices: 5, fileVaultPct: nil, compliancePct: nil, staleCount: nil,
            osCurrentPct: nil, crowdstrikePct: nil, patchPct: nil, source: "jamf-cli",
            macsLowDiskCount: -1)
        XCTAssertFalse(negative.numbersAreInRange)
    }
}

private final class LockedLines: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []
    func append(_ line: String) { lock.lock(); lines.append(line); lock.unlock() }
    var all: [String] { lock.lock(); defer { lock.unlock() }; return lines }
}
