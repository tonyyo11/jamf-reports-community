import XCTest
@testable import JamfReports

/// The platform choice on the Overviews narrows what the screen draws and nothing else: not
/// Present, the workbook, the HTML report, PDF, CSV, command-line output, webhooks, alerts or AI
/// input. Those never name the choice, so a source scan over the app finds any file that starts to.
final class PlatformLensBoundaryTests: XCTestCase {
    static let allowList: Set<String> = [
        "Services/WorkspaceStore.swift",
        "Views/PlatformLensControl.swift",
        "Views/OverviewView+Header.swift",
        "Views/OverviewView+Layout.swift",
        "Views/OverviewView+Sections.swift",
        "Views/OverviewView+Detail.swift",
        "Views/SchoolOverviewView.swift",
    ]

    private static let pattern = try! NSRegularExpression(
        pattern: #"\b(platformLens|lensPlatforms|showsPlatformLens)\b"#)

    static func names(_ text: String) -> Bool {
        pattern.firstMatch(in: text, range: NSRange(location: 0, length: text.utf16.count)) != nil
    }

    /// The scan's limit: a file that receives the platform as a parameter (`OverviewLens`,
    /// `OverviewLayout.leavesOut`, `PlatformOverview.showing`, `ScoreCardFigures`) names none of
    /// the three properties and is not caught. Their callers are on the allow-list.
    func testLensPropertiesAppearOnlyInTheAllowList() throws {
        let sources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/JamfReports", isDirectory: true)
        let walker = try XCTUnwrap(FileManager.default.enumerator(atPath: sources.path))
        var visited = 0
        var naming: Set<String> = []
        for case let relative as String in walker where relative.hasSuffix(".swift") {
            visited += 1
            let text = try String(
                contentsOf: sources.appendingPathComponent(relative), encoding: .utf8)
            if Self.names(text) { naming.insert(relative) }
        }
        XCTAssertGreaterThan(visited, 100, "the walk found no sources")
        XCTAssertTrue(naming.contains("Services/WorkspaceStore.swift"), "the scan matched nothing")
        XCTAssertEqual(
            naming.subtracting(Self.allowList).sorted(), [],
            "these files name the platform choice; a screen that draws it joins the allow-list, "
                + "anything else takes the platform as a parameter")
    }

    func testTheScanMatchesWholeNamesOnly() {
        for text in ["workspace.platformLens", "var lensPlatforms", "if showsPlatformLens {"] {
            XCTAssertTrue(Self.names(text), text)
        }
        for text in ["PlatformLensControl()", "revalidateLens(platforms:)", "lensChoices"] {
            XCTAssertFalse(Self.names(text), text)
        }
    }
}
