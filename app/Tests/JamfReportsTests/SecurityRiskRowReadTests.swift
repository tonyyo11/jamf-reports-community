import XCTest
@testable import JamfReports

/// `SecurityRiskRow.read(dataDir:)` and the row decoder: what a collected `security-risk`
/// snapshot gives back, and why it gives nothing.
final class SecurityRiskRowReadTests: XCTestCase {
    private var dataDir: URL!

    override func setUpWithError() throws {
        dataDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SRRead-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true)
        let root = dataDir!
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
    }

    private var kindDir: URL {
        dataDir.appendingPathComponent(ReportEngine.securityRiskKind, isDirectory: true)
    }

    private let snapshotName = "security-risk_20261201T090000.json"

    @discardableResult
    private func write(_ text: String, as file: String? = nil) throws -> URL {
        try FileManager.default.createDirectory(at: kindDir, withIntermediateDirectories: true)
        let url = kindDir.appendingPathComponent(file ?? snapshotName)
        try Data(text.utf8).write(to: url)
        return url
    }

    private func decode(_ json: String) throws -> [SecurityRiskRow] {
        try XCTUnwrap(SecurityRiskRow.rows(from: Data(json.utf8)))
    }

    private func reducedFixture() throws -> Data {
        let raw = try Data(contentsOf: TestFixtures.dir("security-cloud/risk-list.json"))
        return try XCTUnwrap(ReportEngine.reducingSecurityRisk(raw))
    }

    private func unreadableReason(_ read: SecurityRiskRead) -> String? {
        if case .notCollected(.unreadable(let reason)) = read { return reason }
        return nil
    }

    // MARK: - read

    func testMissingFolderIsNeverCollected() throws {
        XCTAssertEqual(SecurityRiskRow.read(dataDir: dataDir), .notCollected(.neverCollected))
        try FileManager.default.createDirectory(at: kindDir, withIntermediateDirectories: true)
        XCTAssertEqual(SecurityRiskRow.read(dataDir: dataDir), .notCollected(.neverCollected))
    }

    func testLinkedNewestFileIsUnreadableNotAPlainFile() throws {
        let real = try write("[]", as: "security-risk_20261101T090000.json")
        try FileManager.default.createSymbolicLink(
            at: kindDir.appendingPathComponent(snapshotName), withDestinationURL: real)
        let planted = SecurityRiskRead.notCollected(.unreadable("not a regular file"))
        XCTAssertEqual(SecurityRiskRow.read(dataDir: dataDir), planted, "a link inside the folder")
        let outside = FileManager.default.temporaryDirectory
            .appendingPathComponent("SRRead-out-\(UUID().uuidString).json")
        try Data("[]".utf8).write(to: outside)
        addTeardownBlock { try? FileManager.default.removeItem(at: outside) }
        let link = kindDir.appendingPathComponent(snapshotName)
        try FileManager.default.removeItem(at: link)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
        XCTAssertEqual(SecurityRiskRow.read(dataDir: dataDir), planted, "a link that leaves it")
    }

    func testKindFolderThatIsALinkIsUnreadable() throws {
        let elsewhere = dataDir.appendingPathComponent("elsewhere", isDirectory: true)
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        try Data("[]".utf8).write(to: elsewhere.appendingPathComponent(snapshotName))
        try FileManager.default.createSymbolicLink(at: kindDir, withDestinationURL: elsewhere)
        XCTAssertNotNil(unreadableReason(SecurityRiskRow.read(dataDir: dataDir)))
    }

    func testOversizeFileIsUnreadable() throws {
        let url = try write("[]")
        // A sparse file one byte past the snapshot limit, so the test writes almost nothing.
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: UInt64(BoundedFile.snapshotLimit) + 1)
        try handle.close()
        XCTAssertEqual(
            unreadableReason(SecurityRiskRow.read(dataDir: dataDir)), "larger than the read limit")
    }

    func testUnreadableReasonCarriesNoPathOrSystemText() throws {
        let url = try write("[]")
        // Mode 0 makes the open fail with EACCES, whose strerror text is system wording.
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: url.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path) }
        let reason = try XCTUnwrap(unreadableReason(SecurityRiskRow.read(dataDir: dataDir)))
        XCTAssertEqual(reason, "the file could not be read")
        XCTAssertFalse(reason.contains(dataDir.path))
        XCTAssertFalse(reason.contains("Permission denied"))
    }

    func testUndecodableFileIsUnreadable() throws {
        try write("this is not json")
        XCTAssertNotNil(unreadableReason(SecurityRiskRow.read(dataDir: dataDir)))
        try write(#"{"rows": []}"#)
        XCTAssertNotNil(unreadableReason(SecurityRiskRow.read(dataDir: dataDir)), "not a list")
    }

    func testEmptyListIsRowsEmptyNotNeverCollected() throws {
        try write("[]")
        XCTAssertEqual(SecurityRiskRow.read(dataDir: dataDir), .rows([]))
    }

    func testTheFixtureReadsEveryKeptField() throws {
        try write(String(decoding: reducedFixture(), as: UTF8.self))
        guard case .rows(let rows) = SecurityRiskRow.read(dataDir: dataDir) else {
            return XCTFail("the fixture did not read")
        }
        XCTAssertEqual(rows.count, 3)
        let first = rows[0]
        XCTAssertEqual(first.externalId, "a1b2c3d4-0001-4aaa-8bbb-000000000001")
        XCTAssertEqual(first.guid, "3f1c9a52-7b0e-4d6a-9c1e-2a5b8d4e6f01")
        XCTAssertEqual(first.riskCategory, "HIGH")
        XCTAssertEqual(first.status, "NOTIFIED")
        XCTAssertEqual(first.connectorState, "SYNCED_METADATA")
        XCTAssertEqual(first.deploymentState, "NONE")
        XCTAssertEqual(first.osType, "macOS")
        XCTAssertEqual(first.lastDnsTraffic, Date(timeIntervalSince1970: 1_762_000_300.001))
        XCTAssertEqual(rows.map(\.osType), ["macOS", "iPadOS", "iOS"])
    }

    func testLoadOnAPlantedNewestFileIsNilAndTheSummaryFigureUnchanged() throws {
        let workspace = try XCTUnwrap(WorkspaceID("srread"))
        let landed: Set<String> = [ReportEngine.securityRiskKind]
        func figures() -> SecurityCloudSummaryFigures? {
            ReportEngine.securityCloudSummaryFigures(
                dataDir: dataDir, workspace: workspace, landed: landed, hasInventory: false,
                now: .testNoon, keys: nil, withheldReason: nil,
                recordedMobile: nil, onLine: { _ in })
        }
        let real = try write(String(decoding: reducedFixture(), as: UTF8.self))
        XCTAssertEqual(SecurityRiskRow.load(dataDir: dataDir)?.count, 3)
        XCTAssertEqual(figures()?.count, 3)
        try FileManager.default.createSymbolicLink(
            at: kindDir.appendingPathComponent("security-risk_20261202T090000.json"),
            withDestinationURL: real)
        XCTAssertNil(SecurityRiskRow.load(dataDir: dataDir))
        XCTAssertNil(figures())
    }

    // MARK: - Row decoder

    func testNonStringDnsTrafficReadsNil() throws {
        for value in ["true", "{}", "[]", "null", #""not a date""#, #""1762000300001""#] {
            let rows = try decode(#"[{"externalId":"a","lastDnsTraffic":\#(value)}]"#)
            XCTAssertNil(rows[0].lastDnsTraffic, value)
            XCTAssertEqual(rows[0].externalId, "a")
        }
    }

    func testAnISOStringDnsTrafficDecodes() throws {
        let plain = try decode(#"[{"lastDnsTraffic":"2025-11-01T12:00:00Z"}]"#)
        XCTAssertEqual(plain[0].lastDnsTraffic, Date(timeIntervalSince1970: 1_761_998_400))
        let fractional = try decode(#"[{"lastDnsTraffic":"2025-11-01T12:00:00.500Z"}]"#)
        XCTAssertEqual(fractional[0].lastDnsTraffic, Date(timeIntervalSince1970: 1_761_998_400.5))
    }

    func testSecondsSizedDnsTrafficReadsNilAndSortsAsNoDate() throws {
        let rows = try decode(
            #"[{"externalId":"aaa","lastDnsTraffic":1762000300},"#
            + #"{"externalId":"aaa","lastDnsTraffic":1762000300001}]"#)
        XCTAssertNil(rows[0].lastDnsTraffic)
        var record = DeviceInventoryRecord.empty(id: "r", source: "test")
        record.udid = "AAA"
        let result = SecurityCloudCorrelation.build(rows: rows, inventory: [record])
        XCTAssertEqual(result.pairs.map(\.rowIndex), [1])
    }

    func testMillisecondDnsTrafficInsideTheBoundDecodes() throws {
        let rows = try decode(
            #"[{"lastDnsTraffic":1762000300001},{"lastDnsTraffic":1420070399999},"#
            + #"{"lastDnsTraffic":4102444800001}]"#)
        XCTAssertEqual(rows[0].lastDnsTraffic, Date(timeIntervalSince1970: 1_762_000_300.001))
        XCTAssertNil(rows[1].lastDnsTraffic, "just before 2015-01-01")
        XCTAssertNil(rows[2].lastDnsTraffic, "just after 2100-01-01")
    }

    func testOneOddFieldDoesNotFailTheRow() throws {
        let rows = try decode(
            #"[{"externalId":"a","status":7,"riskCategory":"HIGH","hardwareSpec":null},"#
            + #"{"externalId":"b","guid":false,"hardwareSpec":"mac","connectorState":"OK"},"#
            + #"{"externalId":"c","hardwareSpec":{"osType":3}}]"#)
        XCTAssertEqual(rows.count, 3)
        XCTAssertEqual([rows[0].status, rows[0].riskCategory, rows[0].osType], [nil, "HIGH", nil])
        XCTAssertEqual([rows[1].guid, rows[1].connectorState, rows[1].osType], [nil, "OK", nil])
        XCTAssertNil(rows[2].osType)
    }
}
