import Foundation
import XCTest
@testable import JamfReports

/// Icons that sit beside text or inside a labelled control must not speak their symbol name
/// ("clock", "tag") to VoiceOver, and an icon that carries meaning on its own must say it.
///
/// The test reads the views' source, not their accessibility tree: a SwiftUI view hosted in a
/// unit test exposes no labels to the accessibility API (checked: every button of a hosted
/// screen read back with an empty label, and no image appeared). Each row names a view file,
/// the `Image(systemName:)` line to find by its argument, and what the view must do about it:
///
/// - `.hidden`: the image's own modifier chain has `.accessibilityHidden(true)`.
/// - `.labeled`: its own chain has `.accessibilityLabel(`.
/// - `.parentLabel(text, within:)`: the control around it sets an `.accessibilityLabel` that
///   contains `text`, within the next 25 lines unless the row says more, so the icon is spoken
///   as that label.
///
/// A row whose image is gone, or whose view no longer does what it says, fails. A new icon
/// is not found by this test: add a row when you add one that needs a treatment.
final class IconAccessibilityTests: XCTestCase {

    enum Treatment: Equatable {
        case hidden
        case labeled
        case parentLabel(String, within: Int = 25)
    }

    struct Row {
        let file: String
        /// The text that follows `Image(systemName: ` on the line to check.
        let argument: String
        let treatment: Treatment
    }

    private let rows: [Row] = [
        // Sidebar
        .init(file: "Sidebar.swift", argument: "item.sfSymbol",
              treatment: .parentLabel("navAccessibilityLabel", within: 60)),
        .init(file: "Sidebar.swift", argument: "\"checkmark\"", treatment: .hidden),
        .init(file: "Sidebar.swift", argument: "\"chevron.up.chevron.down\"", treatment: .hidden),

        // SchedulesView
        .init(file: "SchedulesView.swift", argument: "\"clock\"", treatment: .hidden),
        .init(file: "SchedulesView.swift", argument: "\"xmark\")",
              treatment: .parentLabel("Close run log")),
        .init(file: "SchedulesView.swift", argument: "\"ellipsis.circle\"",
              treatment: .parentLabel("Actions for")),
        .init(file: "SchedulesView.swift", argument: "icon)", treatment: .hidden),
        .init(file: "SchedulesView.swift", argument: "\"xmark.circle.fill\"",
              treatment: .parentLabel("Close new schedule")),

        // SourcesView
        .init(file: "SourcesView.swift", argument: "\"exclamationmark.triangle.fill\"",
              treatment: .labeled),
        .init(file: "SourcesView.swift", argument: "\"bolt.fill\"", treatment: .hidden),
        .init(file: "SourcesView.swift", argument: "\"externaldrive\"", treatment: .hidden),

        // SourceTimingCard (on Data Sources)
        .init(file: "SourceTimingCard.swift", argument: "\"stopwatch\")", treatment: .hidden),
        .init(file: "SourceTimingCard.swift", argument: "icon)", treatment: .hidden),

        // BackupsView
        .init(file: "BackupsView.swift", argument: "\"tag\"", treatment: .hidden),
        .init(file: "BackupsView.swift", argument: "\"terminal\"", treatment: .hidden),

        // ConfigView
        .init(file: "ConfigView.swift", argument: "\"ellipsis\"",
              treatment: .parentLabel("actionsMenuLabel")),
        .init(file: "ConfigView.swift", argument: "\"trash\"", treatment: .parentLabel("Remove")),
        .init(file: "ConfigView.swift", argument: "\"minus.circle.fill\"",
              treatment: .parentLabel("removeButtonLabel")),
    ]

    // MARK: - Reading the source

    private var views: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/JamfReports/Views", isDirectory: true)
    }

    private func lines(of file: String) throws -> [String] {
        try String(contentsOf: views.appendingPathComponent(file), encoding: .utf8)
            .components(separatedBy: "\n")
    }

    /// The image's own line and the modifiers written directly under it, up to the first line
    /// that is not one.
    static func ownChain(after index: Int, in lines: [String]) -> String {
        var chain: [String] = [lines[index]]
        var next = index + 1
        while next < lines.count, next <= index + 10,
              lines[next].trimmingCharacters(in: .whitespaces).hasPrefix(".") {
            chain.append(lines[next])
            next += 1
        }
        return chain.joined(separator: "\n")
    }

    /// True when `treatment` holds for the image on line `index`.
    static func holds(_ treatment: Treatment, at index: Int, in lines: [String]) -> Bool {
        let own = ownChain(after: index, in: lines)
        switch treatment {
        case .hidden:
            return own.contains(".accessibilityHidden(true)")
        case .labeled:
            return own.contains(".accessibilityLabel(")
        case .parentLabel(let text, let within):
            // The label may open on one line and name its text on the next.
            let window = lines[index ..< min(lines.count, index + within)].joined(separator: "\n")
            var rest = Substring(window)
            while let call = rest.range(of: ".accessibilityLabel(") {
                if rest[call.upperBound...].prefix(120).contains(text) { return true }
                rest = rest[call.upperBound...]
            }
            return false
        }
    }

    // MARK: - The views

    func testEveryRowFindsItsImageAndTheViewTreatsItAsTheRowSays() throws {
        for row in rows {
            let source = try lines(of: row.file)
            let hits = source.indices.filter {
                source[$0].contains("Image(systemName: \(row.argument)")
            }
            XCTAssertFalse(hits.isEmpty,
                           "\(row.file): no Image(systemName: \(row.argument) — drop or fix the row")
            for index in hits {
                XCTAssertTrue(
                    Self.holds(row.treatment, at: index, in: source),
                    "\(row.file):\(index + 1) Image(systemName: \(row.argument) is not "
                        + "\(row.treatment)")
            }
        }
    }

    // MARK: - The check itself

    func testTheCheckSeesAHiddenIconAndMissesAnUntreatedOne() {
        let hidden = [
            "Image(systemName: \"tag\")",
            "    .font(.system(size: 12))",
            "    .accessibilityHidden(true)",
        ]
        let bare = [
            "Image(systemName: \"tag\")",
            "    .font(.system(size: 12))",
            "TextField(\"Label\", text: $label)",
        ]
        XCTAssertTrue(Self.holds(.hidden, at: 0, in: hidden))
        XCTAssertFalse(Self.holds(.hidden, at: 0, in: bare))
        XCTAssertFalse(Self.holds(.labeled, at: 0, in: hidden))
    }

    func testAParentLabelMustNameWhatTheRowExpects() {
        let source = [
            "Image(systemName: \"xmark\")",
            "}",
            ".buttonStyle(.plain)",
            ".accessibilityLabel(\"Close run log\")",
        ]
        XCTAssertTrue(Self.holds(.parentLabel("Close run log"), at: 0, in: source))
        XCTAssertFalse(Self.holds(.parentLabel("Cancel"), at: 0, in: source))
    }
}
