import XCTest

/// Whether a line of config.yaml stands at the margin has one answer, `YAMLCodec.isAtMargin`, the
/// one the reader gives: only a space or a tab indents. A test of its own at another site counts
/// other white space too, and a save then takes such a line for part of the section above it.
final class ConfigMarginScanTests: XCTestCase {

    private var sources: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/JamfReports", isDirectory: true)
    }

    private func matches(_ pattern: String, in text: String) throws -> [String] {
        let regex = try NSRegularExpression(pattern: pattern)
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text))
            .compactMap { Range($0.range, in: text).map { String(text[$0]) } }
    }

    func testNoSiteAsksForWhiteSpaceAtTheStartOfALine() throws {
        let files = try XCTUnwrap(FileManager.default.enumerator(
            at: sources, includingPropertiesForKeys: nil))
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        XCTAssertGreaterThan(files.count, 100)
        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8)
            // A value's own first character, which decides its quotes, is not a line's margin.
            let found = try matches(#"[\w\])]+\??\.first\??\.isWhitespace"#, in: text)
                .filter { !($0 == "value.first?.isWhitespace"
                    && file.lastPathComponent == "YAMLCodec.swift") }
            XCTAssertEqual(
                found, [], "\(file.lastPathComponent): ask YAMLCodec.isAtMargin(line) instead")
        }
    }

    func testTheSectionsAndTheHoldAskTheSharedRule() throws {
        for (path, sites) in [
            "Services/YAMLCodec.swift": 2, "Services/ConfigService+HeldBlocks.swift": 1,
            "Services/ConfigService+UnreadLines.swift": 1,
        ] {
            let text = try String(
                contentsOf: sources.appendingPathComponent(path), encoding: .utf8)
            XCTAssertEqual(
                try matches(#"(?<!func )isAtMargin\("#, in: text).count, sites, path)
            XCTAssertEqual(
                try matches(#"\.first\??\s*[!=]=\s*"( |\\t)""#, in: text).count,
                path.contains("YAMLCodec") ? 2 : 0, "\(path): only the rule itself compares")
        }
    }
}
