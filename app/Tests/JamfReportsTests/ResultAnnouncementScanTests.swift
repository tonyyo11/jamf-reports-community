import Foundation
import XCTest

/// A result or failure a screen shows away from the reader's focus is spoken (WCAG 4.1.3): the
/// block that shows it calls `.announces` or passes `announcement:`.
final class ResultAnnouncementScanTests: XCTestCase {

    /// Shown in a block that does not say it itself.
    private static let saidElsewhere = [
        "CSVEAWalkthroughSheet.swift adoptError",  // the sheet's onChange
        "PresentView+Steps.swift saveError",  // beside the block
    ]

    func testEveryShownResultOrErrorIsAnnounced() throws {
        let views = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/JamfReports/Views", isDirectory: true)
        let opening = try NSRegularExpression(pattern: #"if let (\w+)(?: = ([^{\n]*?))? ?\{"#)
        let walker = try XCTUnwrap(FileManager.default.enumerator(atPath: views.path))
        var shown = 0
        for case let path as String in walker where path.hasSuffix(".swift") {
            let text = try String(contentsOf: views.appendingPathComponent(path), encoding: .utf8)
            for match in opening.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                let head = try XCTUnwrap(Range(match.range, in: text))
                let header = String(text[head])
                let name = try XCTUnwrap(Range(match.range(at: 1), in: text).map { text[$0] })
                guard header.contains("rror") || header.contains(".line(for:") else { continue }
                let block = Self.block(after: head.upperBound, in: text)
                // What shows nothing only acts on the value.
                guard ["Text(", "Banner", "Note", "Line(", "caption("]
                    .contains(where: block.contains) else { continue }
                shown += 1
                // `PartialReadBanner` announces itself.
                let said = block.contains("announc") || block.contains("artialReadBanner")
                    || Self.saidElsewhere.contains("\(URL(fileURLWithPath: path).lastPathComponent) \(name)")
                XCTAssertTrue(said, "\(path): \(name) is shown and never announced")
            }
        }
        XCTAssertGreaterThanOrEqual(shown, 30, "the scan no longer finds the result lines")
    }

    /// The text up to the brace that closes the one before `start`.
    private static func block(after start: String.Index, in text: String) -> String {
        var depth = 1
        var index = start
        while index < text.endIndex, depth > 0 {
            if text[index] == "{" { depth += 1 }
            if text[index] == "}" { depth -= 1 }
            index = text.index(after: index)
        }
        return String(text[start..<index])
    }
}
