import XCTest

/// A figure's date is the date of the file its values were read from. Listing the folder again to
/// date them, or choosing between two files in the date call itself, dates one file's values by
/// another's name. This scan sees those two shapes; which of two already picked files supplied
/// the rows is pinned by behaviour (`testMobileDevicesAreDatedByTheFileThatSuppliedThem`,
/// `testMacsAreDatedByTheFileThatSuppliedThem`).
final class DatedFromItsReadScanTests: XCTestCase {
    private static let patterns = [
        // A helper that lists files and answers with a date. (`latestSnapshotDate` and
        // `newestSnapshotDay` answer from the run's own picks and are the seam, not listed.)
        #"(?<!func )\b(newestSnapshotDate|sourceDates|readDates)\("#,
        // A date call whose argument can pick a file.
        #"\b(dateOfData\(\s*in|snapshotDate\(\s*of|snapshotTimestamp\(\s*of)\s*:"#
            + #"[^),]*(\?\?|\s\?\s|newest|latest)"#,
    ].map { try! NSRegularExpression(pattern: $0) }

    /// Sites per file that date no value read elsewhere. A new one is listed only with why.
    private static let allowed: [String: Int] = [
        // Whether the School device scan saved a snapshot since a stopped run; no value is read.
        "JamfReports/Engine/ReportEngine+CollectPlan.swift": 1,
        // Change detection: the stamps the cached facts are keyed on.
        "JamfReports/Services/FleetDeviceStore.swift": 1,
        // How old the files on disk are; no value is read beside these.
        "JamfReports/Services/RefreshCoordinator.swift": 1,
        "JamfReports/Services/SnapshotArchiveService.swift": 1,
        "JamfReports/Services/SnapshotFreshness.swift": 1,
        "JamfReports/Services/WorkspaceStore+Refresh.swift": 1,
        "JamfReports/Views/SourcesView.swift": 1,
    ]

    /// The 1-based lines of `source` where a pattern starts.
    static func sites(in source: String) -> [Int] {
        let range = NSRange(location: 0, length: source.utf16.count)
        return patterns.flatMap { $0.matches(in: source, range: range) }.compactMap {
            Range($0.range, in: source).map {
                source[..<$0.lowerBound].utf8.count { $0 == UInt8(ascii: "\n") } + 1
            }
        }.sorted()
    }

    func testNoDateIsTakenByPickingAFileAgain() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources", isDirectory: true)
        let files = try XCTUnwrap(FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: nil))
        var visited = 0
        var found: Set<String> = []
        for case let url as URL in files where url.pathExtension == "swift" {
            visited += 1
            let name = String(url.path.dropFirst(root.path.count + 1))
            let lines = Self.sites(in: try String(contentsOf: url, encoding: .utf8))
            if lines.isEmpty { continue }
            found.insert(name)
            XCTAssertEqual(
                lines.count, Self.allowed[name, default: 0],
                "app/Sources/\(name) lines \(lines): take the date from the read that supplied "
                    + "the rows (return the file or its date with them); do not pick the file "
                    + "again. A call that dates no value read elsewhere goes in `allowed`, "
                    + "with why.")
        }
        XCTAssertGreaterThan(visited, 50, "the walk visited nothing")
        XCTAssertEqual(Set(Self.allowed.keys).subtracting(found), [], "stale allowance")
    }

    func testTheScanSeesEachForm() {
        for text in [
            "FileManager.newestSnapshotDate(among: files)",
            "DeviceInventoryService.sourceDates(profile: p)",
            "DeviceInventoryService.readDates(profile: p)",
            "FileManager.snapshotTimestamp(of: latest)",
            "FileManager.dateOfData(\n    in: listRead ? listURL : inventoryURL, read: true)",
            "FileManager.snapshotDate(of: source?.url ?? listURL)",
            "FileManager.snapshotDate(of: FileManager.newestJSONFile(in: dir))",
        ] {
            XCTAssertEqual(Self.sites(in: text).count, 1, text)
        }
        XCTAssertEqual(Self.sites(in: "static func sourceDates(profile: String)"), [])
        XCTAssertEqual(Self.sites(in: "FileManager.snapshotDate(of: supplier)"), [])
    }
}
