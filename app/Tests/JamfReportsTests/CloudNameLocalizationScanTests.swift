import XCTest

/// A sentence on screen names a synced folder through `localizedName`. `displayName` is the
/// English form for logs and run reasons, so a sentence built from it stays English in a
/// translated app. A file that interpolates it must be listed here with why it is English.
final class CloudNameLocalizationScanTests: XCTestCase {
    private static let sources = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Sources/JamfReports", isDirectory: true)

    /// File and the lines in it that stay English, with why.
    private static let english: [String: (lines: Int, why: String)] = [
        "BackupMaintenance.swift": (2, "a reason a run records in its log"),
    ]

    func testNoSentenceOnScreenInterpolatesTheEnglishFolderName() throws {
        let interpolation = try NSRegularExpression(
            pattern: #"\\\((?:storage|provider)\.displayName\)"#)
        var found: [String: Int] = [:]
        let files = try XCTUnwrap(FileManager.default.enumerator(
            at: Self.sources, includingPropertiesForKeys: nil))
        for case let url as URL in files where url.pathExtension == "swift" {
            let text = try String(contentsOf: url, encoding: .utf8)
            for line in text.components(separatedBy: "\n") {
                let range = NSRange(location: 0, length: line.utf16.count)
                if interpolation.firstMatch(in: line, range: range) != nil {
                    found[url.lastPathComponent, default: 0] += 1
                }
            }
        }
        XCTAssertEqual(
            found, Self.english.mapValues(\.lines),
            "use `localizedName` in a sentence on screen, or list the file with its reason")
    }
}
