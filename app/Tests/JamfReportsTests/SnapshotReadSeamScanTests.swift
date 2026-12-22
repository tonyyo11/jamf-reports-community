import XCTest

/// The read seam's ratchet: every place that picks the newest snapshot of a kind or reads it
/// without `SnapshotKindRow`/`SnapshotRead` is counted per file, and a count may fall but not rise
/// (review checklist, snapshot-read class). A new reader goes through the seam; one that cannot
/// yet is added to `SnapshotReadScanBaselines` with the reason in the PR body. The pattern is
/// the entry points to a snapshot, not every `JSONSerialization` or `readLogged` call, which
/// would also pin config and backup documents that are not snapshots.
final class SnapshotReadSeamScanTests: XCTestCase {
    private static let sources = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Sources/JamfReports", isDirectory: true)

    /// Newest-file pickers, the bounded snapshot readers, the lenient row decoder and the
    /// null-as-empty-list rewrite.
    static let entryPoint = [
        #"newestJSONFile\("#, #"newestSnapshotFile\("#, #"newestSnapshotURL\("#,
        #"readSnapshotLogged\("#, #"readNewestSnapshotLogged\("#, #"LenientElement<"#,
        #"nullAsEmptyList"#,
    ].joined(separator: "|")

    /// Matches per Swift file under `root`, one per call (`ChecklistClassScanTests.hits`).
    static func counts(under root: URL) throws -> [String: Int] {
        let walker = try XCTUnwrap(FileManager.default.enumerator(atPath: root.path))
        var found: [String: Int] = [:]
        for case let relative as String in walker where relative.hasSuffix(".swift") {
            let source = try String(
                contentsOf: root.appendingPathComponent(relative), encoding: .utf8)
            let hits = try ChecklistClassScanTests.hits(entryPoint, in: source)
            if hits > 0 { found[relative] = hits }
        }
        return found
    }

    /// The files whose count rose above the baseline, or that the baseline does not list.
    static func growth(_ found: [String: Int], _ baseline: [String: Int]) -> [String] {
        found.filter { $0.value > baseline[$0.key, default: 0] }
            .map { "\($0.key): \($0.value) (baseline \(baseline[$0.key, default: 0]))" }.sorted()
    }

    func testNoSnapshotReadEntryPointAppearsOutsideTheBaseline() throws {
        let found = try Self.counts(under: Self.sources)
        // A tree walk that found nothing passes the growth check on its own.
        XCTAssertFalse(found.isEmpty, "the scan found no snapshot read in the whole tree")
        XCTAssertNotNil(found["Services/SnapshotKindRow.swift"], "the scan is rooted off the tree")
        let grown = Self.growth(found, SnapshotReadScanBaselines.entryPoints)
        XCTAssertTrue(
            grown.isEmpty,
            "read the kind through SnapshotKindRow.readNewest and branch on SnapshotRead; a reader "
                + "that cannot yet is added to SnapshotReadScanBaselines with the reason\n"
                + grown.joined(separator: "\n"))
    }

    // MARK: - Fixtures: growth only fails above a baseline, so a pattern that matched nothing
    // would pass the scan above.

    func testEachEntryPointMatchesAKnownBadLine() throws {
        for line in [
            "let url = FileManager.newestJSONFile(in: folder)",
            "let url = fm.newestSnapshotFile(kind: \"x\", in: dir)",
            "let url = FileManager.newestSnapshotURL(kind: \"x\", in: dir)",
            "let data = BoundedFile.readSnapshotLogged(url)",
            "let data = BoundedFile.readNewestSnapshotLogged(kind: \"x\", in: dir)",
            "let rows = try decoder.decode([LenientElement<Row>].self, from: data)",
            "decode([Row].self, from: data.nullAsEmptyList)",
        ] {
            XCTAssertEqual(try ChecklistClassScanTests.hits(Self.entryPoint, in: line), 1, line)
        }
    }

    func testTheCountIsPerCallAndNotPerBlockAndCommentsAreSkipped() throws {
        let source = """
            // a comment naming newestJSONFile( is not a call
            let a = FileManager.newestJSONFile(in: x), b = FileManager.newestJSONFile(in: y)
            let c = BoundedFile.readSnapshotLogged(url)
            """
        XCTAssertEqual(try ChecklistClassScanTests.hits(Self.entryPoint, in: source), 3)
        XCTAssertEqual(try ChecklistClassScanTests.hits(Self.entryPoint, in: "let x = 1"), 0)
    }

    func testGrowthNamesAFileOverItsBaselineAndAFileTheBaselineLacks() {
        XCTAssertEqual(Self.growth(["A.swift": 2], ["A.swift": 1]), ["A.swift: 2 (baseline 1)"])
        XCTAssertEqual(Self.growth(["B.swift": 1], [:]), ["B.swift: 1 (baseline 0)"])
        XCTAssertEqual(Self.growth(["A.swift": 1], ["A.swift": 2]), [], "a count may fall")
        XCTAssertEqual(Self.growth([:], ["A.swift": 2]), [], "a site removed is not growth")
    }
}
