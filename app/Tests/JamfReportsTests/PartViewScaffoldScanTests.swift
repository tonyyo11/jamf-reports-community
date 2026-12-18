import Foundation
import XCTest
@testable import JamfReports

/// `PartHostView` hands its switcher to the part through the `partHeader` environment, and
/// only `PageScaffold` draws it. A part whose body stops opening `PageScaffold` loses its
/// switcher without a build error, and a sheet that opens `PageScaffold` would draw a second
/// header, so this reads the sources of every part view and of the sheets they present.
final class PartViewScaffoldScanTests: XCTestCase {
    private static let partViews = [
        "SecurityPostureView", "ProtectView", "SecurityCloudPartView", "CompliancePostureView",
        "ComplianceBenchmarksView", "PatchView", "UpdatesView", "ReportsView", "RunsView",
    ]

    private var sources: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/JamfReports", isDirectory: true)
    }

    private func read(_ view: String) throws -> String {
        try String(
            contentsOf: sources.appendingPathComponent("Views/\(view).swift"), encoding: .utf8)
    }

    func testEveryPartViewBodyOpensPageScaffold() throws {
        for view in Self.partViews {
            let lines = try read(view).components(separatedBy: "\n")
            let body = try XCTUnwrap(
                lines.firstIndex { $0 == "    var body: some View {" }, "\(view) has no body")
            let opening = lines[(body + 1)...].prefix(3)
                .map { $0.trimmingCharacters(in: .whitespaces) }
            XCTAssertTrue(opening.contains { $0.hasPrefix("PageScaffold") },
                          "\(view)'s body must open PageScaffold, which draws the part header")
        }
    }

    func testNoSheetAPartPresentsOpensPageScaffold() throws {
        let sheet = try NSRegularExpression(
            pattern: #"\.sheet\([^{]*\{\s*(?:NavigationStack \{\s*)?(?:if [^{]*\{\s*)?(\w+)\("#)
        var presented: Set<String> = []
        for view in Self.partViews {
            let text = try read(view)
            let range = NSRange(text.startIndex..., in: text)
            for match in sheet.matches(in: text, range: range) {
                if let name = Range(match.range(at: 1), in: text) { presented.insert(String(text[name])) }
            }
        }
        XCTAssertTrue(presented.isSuperset(of: ["PeriodReportSheet", "GenerateSheet"]),
                      "the scan found \(presented.sorted())")
        let files = FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" } ?? []
        for name in presented {
            let defining = try files.filter {
                try String(contentsOf: $0, encoding: .utf8).contains("struct \(name)")
            }
            for file in defining {
                let text = try String(contentsOf: file, encoding: .utf8)
                XCTAssertFalse(text.contains("PageScaffold"),
                               "\(name) is a sheet; PageScaffold would draw a part header in it")
            }
        }
    }
}
