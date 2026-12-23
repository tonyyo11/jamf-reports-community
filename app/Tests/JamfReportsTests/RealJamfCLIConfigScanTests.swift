import XCTest

/// jamf-cli's config file holds a Mac's credentials-adjacent settings, and a test must never read
/// it: every caller takes `ProfileService.defaultConfigFileURL`, which is nil in a test process.
/// The one place that builds the real path is `ProfileService`, which names it twice, in
/// `jamfCLIConfigFileURL` and in `defaultConfigFileURL`. A caller that names `jamfCLIConfigFileURL()`
/// itself, or spells the path out, reads the real file in a test, and fails here: take
/// `defaultConfigFileURL`, or take the URL as a parameter and pass a temporary one.
final class RealJamfCLIConfigScanTests: XCTestCase {
    private static let sources = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Sources/JamfReports", isDirectory: true)

    private static let real = [
        #"\bjamfCLIConfigFileURL\s*\("#,
        #"jamf-cli/config\.yaml"#,
    ].map { try! NSRegularExpression(pattern: $0) }

    /// The lines of `source` that build the real path, comment lines left out.
    static func sites(in source: String) -> Int {
        source.split(separator: "\n", omittingEmptySubsequences: false).filter { line in
            let text = String(line)
            guard !text.drop(while: { $0 == " " }).hasPrefix("//") else { return false }
            let range = NSRange(text.startIndex..., in: text)
            return real.contains { $0.firstMatch(in: text, range: range) != nil }
        }.count
    }

    /// What the walk found, by path under `Sources/JamfReports`.
    private func found() throws -> [String: Int] {
        let files = try XCTUnwrap(FileManager.default.enumerator(
            at: Self.sources, includingPropertiesForKeys: nil))
        var found: [String: Int] = [:]
        var visited = 0
        defer { XCTAssertGreaterThan(visited, 100, "the walk visited nothing") }
        for case let url as URL in files where url.pathExtension == "swift" {
            visited += 1
            let hits = Self.sites(in: try String(contentsOf: url, encoding: .utf8))
            if hits > 0 { found[String(url.path.dropFirst(Self.sources.path.count + 1))] = hits }
        }
        return found
    }

    /// The path is built in `jamfCLIConfigFileURL` and used in `defaultConfigFileURL`, and in no
    /// other file; a default argument or a view that calls it reads the real file under test.
    func testNoCallerNamesTheRealJamfCLIConfigFile() throws {
        XCTAssertEqual(try found(), ["Services/ProfileService.swift": 3])
    }

    /// The scan sees a call, a default argument and the spelled-out path, and not a comment.
    func testTheScanSeesEachFormOfTheRealPath() {
        XCTAssertEqual(Self.sites(in: "let url = ProfileService.jamfCLIConfigFileURL()"), 1)
        XCTAssertEqual(Self.sites(in: "configURL: URL = ProfileService.jamfCLIConfigFileURL()"), 1)
        XCTAssertEqual(Self.sites(in: #"base.appendingPathComponent("jamf-cli/config.yaml")"#), 1)
        XCTAssertEqual(Self.sites(in: "    // see `ProfileService.jamfCLIConfigFileURL()`"), 0)
        XCTAssertEqual(Self.sites(in: "let url = ProfileService.defaultConfigFileURL"), 0)
    }
}
