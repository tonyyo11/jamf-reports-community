import XCTest
@testable import JamfReports

/// The three Protect set lists (analytic, removable storage control, prevent list): what reaches
/// disk, and the "used by no plan" counts read back from it.
final class ProtectSetAttachmentTests: XCTestCase {

    private func raw(_ name: String) throws -> Data {
        try Data(contentsOf: TestFixtures.dir("protect-sets/\(name)-raw.json"))
    }

    private func reduced(_ kind: String, _ name: String) throws -> Data {
        try XCTUnwrap(ReportEngine.reducingProtect(kind: kind, data: try raw(name)))
    }

    func testOnlyWhetherASetIsAttachedReachesDisk() throws {
        for (kind, name) in [
            (ReportEngine.protectAnalyticSetsKind, "analytic-sets"),
            (ReportEngine.protectStorageControlSetsKind, "removable-storage-control-sets"),
            (ReportEngine.protectPreventListSetsKind, "prevent-list-sets"),
        ] {
            let data = try reduced(kind, name)
            let text = String(decoding: data, as: UTF8.self)
            XCTAssertFalse(text.contains("Invented"), "no set or plan name: \(text)")
            XCTAssertFalse(text.contains("0000"), "no identifier: \(text)")
            let rows = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
            for row in rows { XCTAssertEqual(row.keys.sorted(), ["attached"], kind) }
        }
    }

    func testAbsentAndBlankPlansAreUnattachedAndNamedPlansAreAttached() throws {
        let analytic = try reduced(ReportEngine.protectAnalyticSetsKind, "analytic-sets")
        XCTAssertEqual(String(decoding: analytic, as: UTF8.self),
                       #"[{"attached":false},{"attached":true},{"attached":true}]"#)
        let prevent = try reduced(ReportEngine.protectPreventListSetsKind, "prevent-list-sets")
        XCTAssertEqual(String(decoding: prevent, as: UTF8.self),
                       #"[{"attached":true},{"attached":false}]"#)
        XCTAssertEqual(ProtectSetAttachment.counts(analytic), .counts(met: 1, of: 3))
        XCTAssertEqual(ProtectSetAttachment.counts(prevent), .counts(met: 1, of: 2))
    }

    func testAWrongShapeIsNotSavedAndNoSetsIsAMeasuredZero() {
        let kind = ReportEngine.protectAnalyticSetsKind
        XCTAssertNil(ReportEngine.reducingProtect(kind: kind, data: Data(#"{"a":1}"#.utf8)))
        XCTAssertNil(ReportEngine.reducingProtect(kind: kind, data: Data(#"[1]"#.utf8)))
        for json in ["null", "[]"] {
            let data = ReportEngine.reducingProtect(kind: kind, data: Data(json.utf8))
            XCTAssertEqual(data.flatMap(ProtectSetAttachment.counts), .counts(met: 0, of: 0), json)
        }
    }

    func testRowsWithoutTheAttachedFlagAreUnreadableNotAllAttached() {
        XCTAssertNil(ProtectSetAttachment.counts(Data(#"[{"plans":"x"}]"#.utf8)))
        XCTAssertNil(ProtectSetAttachment.counts(Data(#"{"attached":true}"#.utf8)))
    }

    func testLoadSeparatesNotCollectedUnreadableAndCounts() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-set-attach-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        func save(_ kind: String, _ body: String) throws {
            let folder = dir.appendingPathComponent(kind, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try body.write(to: folder.appendingPathComponent("\(kind)_20261206T090000.json"),
                           atomically: true, encoding: .utf8)
        }
        XCTAssertFalse(ProtectSetAttachment.load(dataDir: dir).hasAnyCollected)
        try save(ReportEngine.protectAnalyticSetsKind, #"[{"attached":false},{"attached":true}]"#)
        try save(ReportEngine.protectStorageControlSetsKind, "not json")
        let loaded = ProtectSetAttachment.load(dataDir: dir)
        XCTAssertEqual(loaded.analytic, .counts(met: 1, of: 2))
        XCTAssertEqual(loaded.storageControl, .unreadable)
        XCTAssertEqual(loaded.preventList, .notCollected)
        XCTAssertEqual(loaded.reportRows.map(\.0), [
            "Analytic sets used by no plan", "Removable storage control sets used by no plan"])
        XCTAssertEqual(loaded.reportRows.first?.1, "1 of 2")
        XCTAssertEqual(loaded.reportRows.last?.1, ProtectConfiguration.unreadableNote)
    }

    func testTheMatrixRunsTheThreeListsAndAnOlderJamfCLISkipsThem() {
        let matrix = ReportEngine.protectCommandMatrix(profile: "p")
        let kinds = [ReportEngine.protectAnalyticSetsKind, ReportEngine.protectStorageControlSetsKind,
                     ReportEngine.protectPreventListSetsKind]
        XCTAssertEqual(Array(matrix.map(\.kind).suffix(3)), kinds)
        XCTAssertEqual(Array(matrix[6].args.dropFirst(3)), ["analytic-sets", "list", "--output", "json"])
        XCTAssertEqual(Array(matrix[7].args.dropFirst(3)),
                       ["removable-storage-control-sets", "list", "--output", "json"])
        XCTAssertEqual(Array(matrix[8].args.dropFirst(3)),
                       ["prevent-list-sets", "list", "--output", "json"])
        for kind in kinds {
            XCTAssertNotNil(ReportEngine.jamfCLISkip(kind, installed: "1.37.0"), kind)
            XCTAssertNotNil(ReportEngine.jamfCLISkip(kind, installed: nil), kind)
            XCTAssertNil(ReportEngine.jamfCLISkip(kind, installed: "1.38.0"), kind)
        }
    }

    func testTheDemoSnapshotCarriesCountsBelowTheTotals() throws {
        let sets = try XCTUnwrap(DemoData.protectSnapshot.setAttachment)
        XCTAssertEqual(sets.analytic, .counts(met: 1, of: 4))
        XCTAssertEqual(sets.preventList, .counts(met: 0, of: 2))
    }
}
