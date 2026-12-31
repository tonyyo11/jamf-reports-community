import Foundation
import XCTest
@testable import JamfReports

/// A confirmation whose button acts on the workspace shown at the click is closed when that
/// workspace changes.
final class WorkspaceDialogResetScanTests: XCTestCase {
    /// Per file: where its reset starts and ends, and the dialogs that name their own target.
    private static let resets: [(file: String, from: String, to: String, own: Set<String>)] = [
        ("ConfigView.swift", #".task(id: "\(workspace.demoMode)|\(workspace.profile)") {"#,
         "workspace.loadConfig()", []),
        // Its button elevates the profile the dialog names.
        ("SourcesView.swift", "private func sourceChanged() {", "\n    }\n",
         ["showElevateScopeConfirm"]),
        ("ProtectProductControl.swift", ".onChange(of: workspace) {", "}", []),
    ]

    private static let views = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Sources/JamfReports/Views", isDirectory: true)

    /// The Config screen's dialogs stay in the file whose reset the test below reads.
    func testTheConfigScreensOtherFilesHoldNoDialog() throws {
        let files = try FileManager.default.contentsOfDirectory(atPath: Self.views.path)
            .filter { $0.hasPrefix("Config") && $0.hasSuffix(".swift") && $0 != "ConfigView.swift" }
        XCTAssertFalse(files.isEmpty)
        for file in files {
            let text = try String(
                contentsOf: Self.views.appendingPathComponent(file), encoding: .utf8)
            for opening in [".confirmationDialog(", ".alert("] {
                XCTAssertFalse(
                    text.contains(opening),
                    "\(file): put \(opening) in ConfigView.swift, or add a row to `resets`.")
            }
        }
    }

    /// The extension attribute sheet starts again for the workspace shown.
    func testTheAdoptSheetStartsAgainForEachWorkspace() throws {
        let call = "CSVEAWalkthroughSheet(profile: workspace.profile)"
        var calls = 0
        for file in try FileManager.default.contentsOfDirectory(atPath: Self.views.path)
        where file.hasSuffix(".swift") {
            let text = try String(
                contentsOf: Self.views.appendingPathComponent(file), encoding: .utf8)
            for rest in text.components(separatedBy: call).dropFirst() {
                calls += 1
                XCTAssertTrue(
                    rest.trimmingCharacters(in: .whitespacesAndNewlines)
                        .hasPrefix(".id(workspace.profile)"),
                    "\(file): give this sheet `.id(workspace.profile)`.")
            }
        }
        XCTAssertGreaterThan(calls, 0, "no call matches: teach this scan the new form")
    }

    func testAConfirmationIsClosedWhenTheWorkspaceChanges() throws {
        let shown = try NSRegularExpression(
            pattern: #"isPresented:\s*(?:\$(\w+)|Binding\(\s*get:\s*\{\s*(\w+) != nil)"#)
        for (file, from, to, own) in Self.resets {
            let text = try String(
                contentsOf: Self.views.appendingPathComponent(file), encoding: .utf8)
            var states: Set<String> = []
            for opening in [".confirmationDialog(", ".alert("] {
                for call in text.components(separatedBy: opening).dropFirst() {
                    let head = String(call.prefix(400))
                    let match = try XCTUnwrap(
                        shown.firstMatch(in: head, range: NSRange(head.startIndex..., in: head)),
                        "\(file): a dialog this scan cannot read; teach it the new form\n\(head)")
                    let name = [1, 2].compactMap { Range(match.range(at: $0), in: head) }.first
                    states.insert(String(head[try XCTUnwrap(name)]))
                }
            }
            XCTAssertFalse(states.isEmpty, "\(file) has no dialog left: drop its row")
            let start = text.range(of: from)?.upperBound
            let reset = start.flatMap { start in
                text.range(of: to, range: start..<text.endIndex).map { text[start..<$0.lowerBound] }
            } ?? ""
            for state in states.subtracting(own).sorted() {
                XCTAssertTrue(
                    reset.contains("\(state) = nil") || reset.contains("\(state) = false"),
                    "\(file): \(state) stays open over another workspace. Clear it in the reset "
                        + "that starts at `\(from)`.")
            }
        }
    }
}
