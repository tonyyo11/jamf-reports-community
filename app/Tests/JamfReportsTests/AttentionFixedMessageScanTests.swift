import XCTest
@testable import JamfReports

/// `AttentionLog.raise(_:fixed:)` stores its text without the name pass, so it takes only text the
/// app wrote: an `LK` literal with nothing interpolated, or a constant that is one.
final class AttentionFixedMessageScanTests: XCTestCase {
    /// A string literal with no `\(`.
    private static let literal = #""(?:[^"\\]|\\[^(])*""#
    /// The constants a `fixed:` argument may name: the file, the literal definition in it, and
    /// its text.
    private static let constants = [
        "ProBackup.unreadableChoiceMessage": (
            "Services/ProBackup.swift",
            "unreadableChoiceMessage =(?:\\s*\(literal)\\s*\\+)*"
                + "\\s*\(literal)[ \\t]*\\n(?![ \\t]*\\+)", ProBackup.unreadableChoiceMessage),
        "pinUnreadableItem": (
            "Services/SharedConfigPin.swift",
            #"pinUnreadableItem: String \{\s*LK\("""(?:(?!""")(?:[^\\]|\\[^(]))*"""\)\s*\}"#,
            SharedConfigPin.pinUnreadableItem),
    ]

    private var sources: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/JamfReports", isDirectory: true)
    }

    private func swiftFiles() throws -> [(path: String, text: String)] {
        let walker = try XCTUnwrap(FileManager.default.enumerator(atPath: sources.path))
        return try walker.compactMap { $0 as? String }.filter { $0.hasSuffix(".swift") }.map {
            ($0, try String(contentsOf: sources.appendingPathComponent($0), encoding: .utf8))
        }
    }

    func testAFixedAlertTakesOnlyTextTheAppWrote() throws {
        let call = try NSRegularExpression(pattern: #"raise\(\s*[^,()]+,\s*fixed:\s*"#)
        let names = Self.constants.keys.map(NSRegularExpression.escapedPattern(for:))
        let allowed = try NSRegularExpression(
            pattern: "(?:LK\\(\(Self.literal)\\)|\(names.joined(separator: "|")))\\s*\\)")
        let quoted = try NSRegularExpression(pattern: #"LK\("((?:[^"\\]|\\[^(])*)"\)"#)
        var calls = 0
        for file in try swiftFiles() {
            let all = NSRange(file.text.startIndex..., in: file.text)
            for match in call.matches(in: file.text, range: all) {
                calls += 1
                let after = NSRange(
                    location: NSMaxRange(match.range),
                    length: all.length - NSMaxRange(match.range))
                XCTAssertNotNil(
                    allowed.firstMatch(in: file.text, options: .anchored, range: after),
                    "\(file.path): a fixed alert takes a literal or a listed constant")
                if let text = quoted.firstMatch(in: file.text, options: .anchored, range: after),
                   let found = Range(text.range(at: 1), in: file.text) {
                    XCTAssertTrue(
                        AttentionItem.fixedMessages.contains(String(file.text[found])),
                        "\(file.path): add it to AttentionItem.fixedMessages")
                }
            }
        }
        XCTAssertGreaterThanOrEqual(calls, 7, "the scan no longer finds the calls")
    }

    /// Through the name pass, a fixed alert is left out just when the file it is about is unread.
    func testAnAlertThatIsOnlyALiteralIsRaisedAsFixed() throws {
        let redacted = try NSRegularExpression(
            pattern: "raise\\(\\s*\\.\\w+,\\s*LK\\(\(Self.literal)\\)\\s*\\)")
        for file in try swiftFiles() {
            let all = NSRange(file.text.startIndex..., in: file.text)
            XCTAssertNil(
                redacted.firstMatch(in: file.text, range: all), "\(file.path): use fixed:")
        }
    }

    /// A stored line keeps the sentence true when it was written, so both are fixed.
    func testBothWithheldSentencesAreFixed() {
        XCTAssertEqual(AttentionItem.withheldTexts.count, 2)
        XCTAssertTrue(
            Set(AttentionItem.withheldTexts).isSubset(of: AttentionItem.fixedMessages))
    }

    func testEachNamedConstantIsALiteral() throws {
        for (name, (path, definition, text)) in Self.constants {
            XCTAssertTrue(
                AttentionItem.fixedMessages.contains(text), "\(name): add it to fixedMessages")
            let text = try String(
                contentsOf: sources.appendingPathComponent(path), encoding: .utf8)
            XCTAssertNotNil(
                text.range(of: definition, options: .regularExpression), "\(name) in \(path)")
        }
    }
}
