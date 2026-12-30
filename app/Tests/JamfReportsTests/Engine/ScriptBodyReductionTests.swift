import Foundation
import XCTest
@testable import JamfReports

/// The saved `scripts` and `computer-extension-attributes` snapshots hold no script text, which
/// nothing reads.
final class ScriptBodyReductionTests: XCTestCase {

    private final class Lines: @unchecked Sendable {
        private let lock = NSLock()
        private var held: [CLIBridge.LogLine] = []
        func add(_ line: CLIBridge.LogLine) { lock.withLock { held.append(line) } }
        var all: [CLIBridge.LogLine] { lock.withLock { held } }
    }

    private var dataDir: URL!

    override func setUpWithError() throws {
        dataDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("script-bodies-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dataDir)
    }

    private func save(
        _ kind: String, _ data: Data, keepAccountNames: Bool = false,
        store: StateFileStore? = nil, onLine: @Sendable (CLIBridge.LogLine) -> Void = { _ in }
    ) throws -> (result: ReportEngine.KindCollectResult, files: [Data], verified: Int) {
        let folder = dataDir.appendingPathComponent(kind, isDirectory: true)
        try? FileManager.default.removeItem(at: dataDir)
        let result = try ReportEngine.saveCollectedPayload(
            kind: kind, data: data, outcome: ReportEngine.CollectOutcome(kind: kind, exitCode: 0),
            isPartialFailure: false, dataDir: dataDir, recordManifest: true,
            keepAccountNames: keepAccountNames, stateStore: store, collectStart: Date(),
            onLine: onLine)
        let files = (try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: nil)) ?? []
        return (
            result,
            try files.filter(SnapshotRewriteWalk.isSnapshotFile).map { try Data(contentsOf: $0) },
            SnapshotManifest.scanWorkspace(dataDir: dataDir).verified)
    }

    private func rows(_ data: Data) throws -> [NSDictionary] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [NSDictionary])
    }

    func testNoScriptTextIsSavedAndEveryOtherKeyStays() throws {
        for (kind, file) in [
            ("scripts", "scripts_2026-04-13T123435205811.json"),
            ("computer-extension-attributes", "computer-extension-attributes.json"),
        ] {
            let printed = try Data(contentsOf: TestFixtures.dir("jamf-cli-data/\(kind)/\(file)"))
            let original = try rows(printed)
            XCTAssertTrue(original.contains {
                ($0["scriptContents"] as? String)?.isEmpty == false
            }, "\(kind): the fixture holds no script to remove")
            for keep in [false, true] {
                let saved = try save(kind, printed, keepAccountNames: keep)
                let bytes = try XCTUnwrap(saved.files.first, kind)
                XCTAssertNil(bytes.range(of: Data(#""scriptContents""#.utf8)), "\(kind) \(keep)")
                XCTAssertEqual(try rows(bytes), original.map { row in
                    let kept = NSMutableDictionary(dictionary: row)
                    kept.removeObject(forKey: "scriptContents")
                    return kept
                }, kind)
                XCTAssertEqual(saved.verified, 1, "\(kind): the manifest names the saved bytes")
            }
        }
    }

    func testAnEmptyAnswerIsSavedAndOneThatCannotBeReducedIsNot() throws {
        for kind in ["scripts", "computer-extension-attributes"] {
            XCTAssertEqual(try save(kind, Data("null".utf8)).files, [Data("null".utf8)], kind)
            let store = StateFileStore(directory: dataDir.appendingPathComponent("state"))
            let lines = Lines()
            let refused = try save(
                kind, Data(#""scriptContents""#.utf8), store: store, onLine: { lines.add($0) })
            XCTAssertFalse(refused.result.saved, kind)
            XCTAssertEqual(refused.files, [], kind)
            XCTAssertNotNil(store.failures(report: kind)?.last, kind)
            XCTAssertTrue(lines.all.contains { $0.level == .warn && $0.text.contains(kind) }, kind)
        }
    }

    func testRowsInsideAResultsEnvelopeAreReducedToo() throws {
        for kind in ["scripts", "computer-extension-attributes"] {
            let printed = Data(
                #"{"totalCount":1,"results":[{"id":"1","scriptContents":"x"}]}"#.utf8)
            let bytes = try XCTUnwrap(try save(kind, printed).files.first, kind)
            XCTAssertEqual(
                try JSONSerialization.jsonObject(with: bytes) as? NSDictionary,
                ["totalCount": 1, "results": [["id": "1"]]], kind)
        }
    }
}
