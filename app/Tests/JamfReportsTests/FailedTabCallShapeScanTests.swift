import XCTest
@testable import JamfReports

/// The guard behind `FailedTabLeftOutTests`: a failure is built in one place, which decides
/// whether its tab stays, and every site that arranges a workbook (Jamf Pro and School) leaves
/// the failed sheets out. A new site that skips either would write half a tab again.
final class FailedTabCallShapeScanTests: XCTestCase {

    private var sources: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/JamfReports", isDirectory: true)
    }

    private func swiftFiles() throws -> [(path: String, lines: [String])] {
        let keys: [URLResourceKey] = [.isRegularFileKey]
        let walker = try XCTUnwrap(FileManager.default.enumerator(
            at: sources, includingPropertiesForKeys: keys))
        var files: [(String, [String])] = []
        for case let url as URL in walker where url.pathExtension == "swift" {
            let text = try String(contentsOf: url, encoding: .utf8)
            files.append((url.path.replacingOccurrences(of: sources.path + "/", with: ""),
                          text.components(separatedBy: "\n")))
        }
        return files
    }

    private func code(_ line: String) -> Bool {
        !line.trimmingCharacters(in: .whitespaces).hasPrefix("//")
    }

    func testASheetFailureIsBuiltInOnePlace() throws {
        var sites: [String] = []
        for (path, lines) in try swiftFiles() {
            for line in lines where code(line) && line.contains("SheetFailure(") {
                sites.append(path)
            }
        }
        XCTAssertEqual(sites, ["Engine/SheetRegistry.swift"], "one factory sets keepsTab")
    }

    func testEveryWorkbookIsArrangedWithItsFailedSheetsLeftOut() throws {
        var sites = 0
        for (path, lines) in try swiftFiles() {
            for line in lines where code(line) && line.contains("workbook.arrange(by:") {
                sites += 1
                // The run's own failures by name: `leavingOut: []` would keep every half tab.
                XCTAssertNotNil(
                    line.range(of: #"leavingOut: (core|school)Failures\)"#,
                               options: .regularExpression), "\(path): \(line)")
            }
        }
        XCTAssertEqual(sites, 2, "the Jamf Pro and the School workbook")
    }
}
