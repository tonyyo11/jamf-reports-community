import XCTest
@testable import JamfReports

/// More places a name or a value from a shared data folder is shown or written: the inventory CSV
/// error, the EA value shape, the workspace tree in a diagnostic bundle. Each takes it as one
/// line, as `PeerFileTextRoutingTests` checks for the first set (review checklist class 11).
@MainActor
final class PeerFileTextSiblingTests: XCTestCase {
    private static let hostile = "a\n[error] forged\u{202E}"

    private func isOneLine(_ text: String) -> Bool {
        text.unicodeScalars.allSatisfy { scalar in
            !CharacterSet.newlines.contains(scalar)
                && scalar.properties.generalCategory != .control
                && !(0x202A...0x202E).contains(scalar.value)
        }
    }

    func testAnInventoryCSVErrorNamesItsFileAsOneLine() {
        let error = InventoryCSV.ReadError(
            fileName: "export\(Self.hostile).csv", reason: "not UTF-8 text")
        XCTAssertTrue(isOneLine(error.errorDescription ?? ""), "\(error.errorDescription ?? "")")
        XCTAssertEqual(error.fileName, "export\(Self.hostile).csv", "the stored name stays whole")
    }

    /// The sheet's banner adds the system's description of the error to the cleaned name, so the
    /// description has to be one line too.
    func testTheImportBannerStaysOneLineWithTheErrorsOwnText() {
        let error = InventoryCSV.ReadError(
            fileName: "export\(Self.hostile).csv", reason: "not UTF-8 text")
        let shown = CSVEAWalkthroughSheet.importFailureText(error, fileName: error.fileName)
        XCTAssertTrue(isOneLine(shown), shown)
    }

    func testAValueShapeCarriesNoBreakOrOverrideFromTheValue() {
        XCTAssertEqual(
            EAParseHealthService.skeleton("ab\ncd\u{202E}e\r\nf"), "xx xx x x",
            "a break or an override is a space in the shape")
        XCTAssertEqual(EAParseHealthService.skeleton("v1.2-beta"), "x9.9-xxxx")
    }

    func testTheWorkspaceTreeListsAFileAndAFolderWithABreakInTheirNamesOnOneLineEach() throws {
        let root = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("JRC-Tree-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        try Data().write(to: root.appendingPathComponent("file\nforged-line.json"))
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent("folder\nforged-dir"),
            withIntermediateDirectories: true)

        let tree = DiagnosticBundleService.buildWorkspaceTree(root: root, name: "ws", maxDepth: 3)
        let lines = tree.components(separatedBy: "\n")
        XCTAssertEqual(lines.count, 3, "the root, one file, one folder: \(lines)")
        XCTAssertFalse(lines.contains { $0.hasPrefix("forged") }, "\(lines)")
        XCTAssertTrue(lines.contains("  fileforged-line.json"), "\(lines)")
        XCTAssertTrue(lines.contains("  folderforged-dir/"), "\(lines)")
    }
}
