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

    /// Whether the first three lines of `lines`' `var body` open `PageScaffold`; nil with no body.
    /// The scan and its fixtures call this one function.
    static func opensPageScaffold(_ lines: [String]) -> Bool? {
        guard let body = lines.firstIndex(where: { $0 == "    var body: some View {" }) else {
            return nil
        }
        return lines[(body + 1)...].prefix(3)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .contains { $0.hasPrefix("PageScaffold") }
    }

    private static let sheetPattern =
        #"\.sheet\([^{]*\{\s*(?:\w+ in\s*)?(?:NavigationStack \{\s*)?(?:if [^{]*\{\s*)?(\w+)\("#

    /// The views the `.sheet(` calls in `text` present.
    static func presentedSheets(in text: String) throws -> [String] {
        let sheet = try NSRegularExpression(pattern: sheetPattern)
        return sheet.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap {
            Range($0.range(at: 1), in: text).map { String(text[$0]) }
        }
    }

    private func read(_ view: String) throws -> String {
        try String(
            contentsOf: sources.appendingPathComponent("Views/\(view).swift"), encoding: .utf8)
    }

    func testEveryPartViewBodyOpensPageScaffold() throws {
        for view in Self.partViews {
            let opens = try XCTUnwrap(
                Self.opensPageScaffold(try read(view).components(separatedBy: "\n")),
                "\(view) has no body")
            XCTAssertTrue(opens,
                          "\(view)'s body must open PageScaffold, which draws the part header")
        }
    }

    func testNoSheetAPartPresentsOpensPageScaffold() throws {
        var presented: Set<String> = []
        for view in Self.partViews {
            presented.formUnion(try Self.presentedSheets(in: try read(view)))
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

    // MARK: - Fixtures: a check that never fails would pass the tests above

    func testABodyThatOpensPageScaffoldIsRecognisedAndOneThatDoesNotIsNot() {
        let opens = ["    var body: some View {", "        PageScaffold {", "            Text(\"x\")",
                     "        }"]
        XCTAssertEqual(Self.opensPageScaffold(opens), true)
        let third = ["    var body: some View {", "        let x = 1", "        let y = 2",
                     "        PageScaffold {"]
        XCTAssertEqual(Self.opensPageScaffold(third), true, "the third line still counts")
        let wrapped = ["    var body: some View {", "        VStack {", "            Text(\"x\")",
                       "            Text(\"y\")", "            PageScaffold {"]
        XCTAssertEqual(Self.opensPageScaffold(wrapped), false, "a body that opens VStack first")
        let fourth = ["    var body: some View {", "        let a = 1", "        let b = 2",
                      "        let c = 3", "        PageScaffold {"]
        XCTAssertEqual(Self.opensPageScaffold(fourth), false, "the fourth line is past the window")
        XCTAssertNil(Self.opensPageScaffold(["struct X: View {", "    let y = 1", "}"]))
    }

    func testTheSheetPatternNamesWhatEachSpellingPresents() throws {
        let direct = ".sheet(isPresented: $show) {\n    PeriodReportSheet(workspace: w)\n}"
        XCTAssertEqual(try Self.presentedSheets(in: direct), ["PeriodReportSheet"])
        let stacked = ".sheet(isPresented: $show) {\n  NavigationStack {\n    GenerateSheet(a)"
        XCTAssertEqual(try Self.presentedSheets(in: stacked), ["GenerateSheet"])
        let guarded = ".sheet(item: $picked) {\n    if let report {\n        RunDetailSheet(report)"
        XCTAssertEqual(try Self.presentedSheets(in: guarded), ["RunDetailSheet"])
        let named = ".sheet(item: $picked) { item in\n    RunDetailSheet(item)\n}"
        XCTAssertEqual(try Self.presentedSheets(in: named), ["RunDetailSheet"], "item in")
        let popover = ".popover(isPresented: $show) {\n    FilterPopover(a)\n}"
        XCTAssertEqual(try Self.presentedSheets(in: popover), [])
    }
}
