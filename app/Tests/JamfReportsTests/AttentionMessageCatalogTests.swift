import Foundation
import XCTest
@testable import JamfReports

/// `AttentionLog.raise` stores its message as English in a status file, and the banner shows it
/// through `LShown`, which looks the English up in the catalog. A message nothing registered with
/// `LK(` at its raise site is not in the catalog, so it shows in English in every language.
/// A message with a name or a count in it has no fixed English to look up, and stays English
/// until the status file stores the parameters (own design).
final class AttentionMessageCatalogTests: XCTestCase {

    /// A raise whose message is a plain string literal, not wrapped in `LK(`.
    private static let fixedLiteral = try! NSRegularExpression(
        pattern: #"\braise\(\s*\.[A-Za-z]+,\s*"[^"\\\n]*"\s*\)"#)

    private func offenders(in text: String) -> Int {
        Self.fixedLiteral.numberOfMatches(in: text, range: NSRange(text.startIndex..., in: text))
    }

    func testTheScanSeesAPlainLiteralAndIgnoresALookedUpOne() {
        XCTAssertEqual(offenders(in: #"AttentionLog.raise(.x, "plain")"#), 1)
        XCTAssertEqual(offenders(in: "AttentionLog.raise(\n    .x, \"plain\")"), 1)
        XCTAssertEqual(offenders(in: #"AttentionLog.raise(.x, LK("plain"))"#), 0)
        XCTAssertEqual(offenders(in: #"raise(.x, "with \(count) in it")"#), 0, "own design")
    }

    func testEveryFixedAttentionMessageIsRegisteredWithLK() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/JamfReports")
        let files = try XCTUnwrap(FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: nil))
        var checked = 0
        for case let url as URL in files where url.pathExtension == "swift" {
            let text = try String(contentsOf: url, encoding: .utf8)
            guard text.contains("raise(") else { continue }
            checked += 1
            XCTAssertEqual(
                offenders(in: text), 0,
                "\(url.lastPathComponent) raises a fixed attention message with no LK(...)")
        }
        XCTAssertGreaterThan(checked, 4, "the scan found no raise sites: did the folder move?")
    }

    /// The message of another workspace's item is shown with its name in front; looking the whole
    /// string up finds nothing, so the item's own message is translated first.
    func testAnotherWorkspacesMessageIsTranslatedBeforeItsNameIsPutInFront() throws {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources/JamfReports/Services/WorkspaceStore+Automation.swift")
        let text = try String(contentsOf: url, encoding: .utf8)
        XCTAssertTrue(text.contains(#"named.message = "\(other): \(LShown(item.message))""#))
    }
}
