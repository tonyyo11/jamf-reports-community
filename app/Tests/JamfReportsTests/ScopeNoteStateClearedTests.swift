import XCTest
@testable import JamfReports

/// A screen holds the saved scope its read counted under in `@State`. Another workspace's
/// setting, or the live one's after demo mode, is never this workspace's note, so the state is
/// cleared when the profile or demo mode changes (Trends does; Overview did not, and drew the
/// last workspace's flip note until its live read landed).
@MainActor
final class ScopeNoteStateClearedTests: XCTestCase {
    private func code(_ file: String) throws -> String {
        try String(
            contentsOf: URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("Sources/JamfReports/Views/\(file)"),
            encoding: .utf8)
            .split(separator: "\n", omittingEmptySubsequences: false)
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
            .joined(separator: "\n")
    }

    /// The text of the closure that follows `onChange(of: <trigger>)`, up to the next modifier.
    private func handler(in text: String, after trigger: String) throws -> String {
        let start = try XCTUnwrap(text.range(of: trigger), "no onChange for \(trigger)")
        let rest = String(text[start.upperBound...])
        return rest.components(separatedBy: "\n        .").first ?? rest
    }

    func testOverviewClearsItsSavedScopeWhenTheProfileOrDemoModeChanges() throws {
        let text = try [
            "OverviewView.swift", "OverviewView+Layout.swift", "OverviewView+Header.swift",
        ].map(code).joined(separator: "\n")
        for trigger in [".onChange(of: workspace.profile)", ".onChange(of: workspace.demoMode)"] {
            XCTAssertTrue(
                try handler(in: text, after: trigger).contains("savedScope = nil"),
                "\(trigger) leaves the last workspace's saved scope on screen")
        }
    }

    func testTrendsClearsItsSavedScopeOnTheSameChanges() throws {
        let text = try code("TrendsView.swift")
        let clearing = try handler(
            in: text,
            after: #".onChange(of: "\(workspaceStore.demoMode)|\(workspaceStore.profile)")"#)
        XCTAssertTrue(clearing.contains("savedScope = nil"))
    }
}
