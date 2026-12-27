import XCTest
@testable import JamfReports

/// A sentence, report title or notification names the product through `ProductName`, so
/// renaming it is one value. This fails on a new literal use of the name in code, in the spaced
/// form, the upper-case form, the compact form as a whole string or a document property, and the
/// compact form inside a sentence; a file that must keep one is listed with why. It looks for the
/// name before 3.0 too, which identifiers and paths keep and prose does not. Identifiers the
/// system keys on (folders, the bundle id, defaults keys, the `jamf-reports` command, a path that
/// ends in `JamfReports.app`) are not the name and are not scanned. The count is exact: removing
/// a use fails until the list is updated, so the list only shrinks.
@MainActor
final class ProductNameScanTests: XCTestCase {
    private static let sources = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Sources/JamfReports", isDirectory: true)

    /// File and the lines in it that keep a literal name, with why.
    private static let literal: [String: (lines: Int, why: String)] = [
        "TrendStore.swift": (1, "a past release's name in a change note: history, not the name now"),
        "RenameUpgrade.swift": (1, "the packaged app's path, a value"),
        "TickerRegistrar.swift": (1, "a trailing comment on a path step"),
    ]

    /// The name before 3.0, spaced and compact: a literal of either in prose is as wrong as one
    /// of today's.
    private static let formerName = "Jamf Reports"
    private static let formerToken = "JamfReports"

    /// What a use of either name looks like, built from the constant so a new value is scanned too.
    private static func pattern() throws -> NSRegularExpression {
        func escaped(_ text: String) -> String { NSRegularExpression.escapedPattern(for: text) }
        var alternatives: [String] = []
        for name in [ProductName.display, formerName] {
            alternatives.append(escaped(name))
            alternatives.append(escaped(name.uppercased()))
        }
        // A full stop counts only where a sentence ends: `"JamfReports.cycleSidebar"` is an
        // identifier.
        let after = #"(?=[ ",:)'’]|\.(?=[ "\\]|$))"#
        for token in [ProductName.token, formerToken] {
            let word = escaped(token)
            alternatives.append("\"" + word + "\"")
            alternatives.append("<Application>" + word)
            alternatives.append("\"" + word + #" \\\("#)
            alternatives.append(#"(?<=[ "(])"# + word + after)
        }
        return try NSRegularExpression(pattern: alternatives.joined(separator: "|"))
    }

    /// Every line of the app's sources that is not a comment, with its file's name.
    private static func codeLines() throws -> [(file: String, line: String)] {
        let files = try XCTUnwrap(FileManager.default.enumerator(
            at: sources, includingPropertiesForKeys: nil))
        var found: [(String, String)] = []
        for case let url as URL in files where url.pathExtension == "swift" {
            let text = try String(contentsOf: url, encoding: .utf8)
            for line in text.components(separatedBy: "\n") {
                let code = line.trimmingCharacters(in: .whitespaces)
                if code.hasPrefix("//") || code.hasPrefix("*") { continue }
                found.append((url.lastPathComponent, line))
            }
        }
        return found
    }

    func testNoCodeNamesTheProductWithALiteral() throws {
        let pattern = try Self.pattern()
        var found: [String: Int] = [:]
        for (file, line) in try Self.codeLines() where file != "ProductName.swift" {
            let range = NSRange(location: 0, length: line.utf16.count)
            if pattern.firstMatch(in: line, range: range) != nil {
                found[file, default: 0] += 1
            }
        }
        XCTAssertEqual(
            found, Self.literal.mapValues(\.lines),
            "read the name from ProductName.display (.token with no space, .listedName for what "
                + "Login Items may show), or list the file with why")
    }

    func testTheNameIsOneValueWithAnUnspacedForm() {
        XCTAssertFalse(ProductName.display.isEmpty)
        XCTAssertEqual(ProductName.token, ProductName.display.replacingOccurrences(of: " ", with: ""))
        XCTAssertFalse(ProductName.token.contains(" "))
    }

    /// The one place a test writes the name out: the others compare with the constants, so a wrong
    /// name used everywhere passes them. The User-Agent is its own value, an identifier on the
    /// wire (no version, no build); a rename that keeps the old wire value writes it out here.
    func testTheNameAndTheUserAgentAreTheWrittenName() {
        let written = "Junco"
        XCTAssertEqual(ProductName.display, written)
        XCTAssertEqual(ProductName.userAgent, written)
    }

    /// The scan reads a sentence's end and leaves an identifier that starts with the name alone.
    func testTheScanSeesBothNamesAndNoIdentifier() throws {
        let pattern = try Self.pattern()
        func finds(_ line: String) -> Bool {
            pattern.firstMatch(in: line, range: NSRange(location: 0, length: line.utf16.count)) != nil
        }
        for name in ["Jamf Reports", "JamfReports", ProductName.display] {
            XCTAssertTrue(finds("Text(\"\(name)\")"), name)
            XCTAssertTrue(finds("L(\"Open \(name).\")"), name)
            XCTAssertTrue(finds("L(\"Quit \(name)'s runs\")"), name)
        }
        XCTAssertFalse(finds("Notification.Name(\"JamfReports.cycleSidebar\")"))
        XCTAssertFalse(finds("appendingPathComponent(\"Logs/JamfReports\")"))
        XCTAssertFalse(finds("URL(fileURLWithPath: \"/Applications/JamfReports.app\")"))
    }

    /// Exact per file, so a header that is dropped or given another value fails here: the two
    /// jamf-cli installer requests are private network calls that no other test reaches.
    func testEveryRequestSendsTheFixedUserAgent() throws {
        var sends: [String: Int] = [:]
        for (file, line) in try Self.codeLines()
        where line.localizedCaseInsensitiveContains("\"User-Agent\"") {
            XCTAssertTrue(line.contains("ProductName.userAgent"), "\(file): \(line)")
            sends[file, default: 0] += 1
        }
        XCTAssertEqual(sends, [
            "AppUpdateCheck.swift": 1, "JamfCLIInstaller.swift": 2,
            "ReportEngine+RunManifest.swift": 1, "HTTPSession.swift": 1,
        ])
    }

    /// The build scripts write the names the Finder, the menu bar and the installer show; CI
    /// never runs them, so a renamed constant with an old script would ship a disagreeing bundle.
    func testBundleNameMatchesProductName() throws {
        let app = Self.sources.deletingLastPathComponent().deletingLastPathComponent()
        let sites = [
            ("build-app.sh", #"<key>CFBundleName</key>\s*<string>([^<]+)</string>"#),
            ("build-app.sh", #"<key>CFBundleDisplayName</key>\s*<string>([^<]+)</string>"#),
            ("build-pkg.sh", #"<title>([^<]+)</title>"#),
        ]
        for (script, pattern) in sites {
            let text = try String(contentsOf: app.appendingPathComponent(script), encoding: .utf8)
            XCTAssertEqual(AppVersionDriftTests.captures(pattern, in: text), [ProductName.display],
                           "\(script) \(pattern) and ProductName.display must be the same name")
        }
    }

    /// The catalog holds `%@` where the name goes. What keeps the old name is a value: two
    /// folders, the tick invocation, and the one key that names a past release.
    func testNoCatalogKeyHardCodesTheName() throws {
        let catalog = Self.sources.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Localization/Localizable.xcstrings")
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: catalog))
        let strings = try XCTUnwrap((json as? [String: Any])?["strings"] as? [String: Any])
        let values = [
            "Application Support/JamfReports", "Logs/JamfReports", "JamfReports --tick",
            "Jamf Reports 2.9",
        ]
        let keys = strings.keys.filter { key in
            let prose = values.reduce(key) { $0.replacingOccurrences(of: $1, with: "") }
            return [ProductName.display, Self.formerName, Self.formerToken].contains {
                prose.contains($0)
            }
        }
        XCTAssertEqual(keys.sorted(), [], "write the name as \\(ProductName.display) so the key holds %@")
    }
}
