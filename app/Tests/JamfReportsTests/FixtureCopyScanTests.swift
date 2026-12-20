import Foundation
import XCTest

/// `FileManager.copyItem` on a fixture copies nothing, with no error, on a checkout iCloud has
/// not finished syncing (`FixtureSupport.swift`). A fixture goes through `TestFixtures.copyFile`.
final class FixtureCopyScanTests: XCTestCase {

    func testNoTestCopiesAFixtureWithCopyItem() throws {
        let tests = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        let walker = try XCTUnwrap(FileManager.default.enumerator(atPath: tests.path))
        // The `at:` argument of a copyItem call: everything up to the `to:` label.
        let call = try NSRegularExpression(
            pattern: #"copyItem\(\s*at:([^;]*?)\bto:"#, options: [.dotMatchesLineSeparators])
        var hits: [String] = []
        for case let relative as String in walker where relative.hasSuffix(".swift") {
            let text = try String(
                contentsOf: tests.appendingPathComponent(relative), encoding: .utf8)
            let range = NSRange(text.startIndex..., in: text)
            for match in call.matches(in: text, range: range) {
                guard let source = Range(match.range(at: 1), in: text),
                      text[source].contains("TestFixtures") else { continue }
                hits.append(relative)
            }
        }
        XCTAssertEqual(hits.sorted(), [],
                       "copy a fixture with TestFixtures.copyFile, not FileManager.copyItem")
    }
}
