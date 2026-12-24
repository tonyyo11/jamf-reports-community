import XCTest
@testable import JamfReports

/// A sentence, report title or notification names the product through `ProductName`, so
/// renaming it is one value. This fails on a new literal use of the name in code, in the spaced
/// form, the upper-case form, the compact form as a whole string or a document property, and the
/// compact form inside a sentence; a file that must keep one is listed with why. Identifiers the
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
        "CommandCatalog+Privileges.swift": (1, "a case's raw value, never shown"),
        "TrendStore.swift": (1, "a past release's name in a change note: history, not the name now"),
        "ScheduleConsolidation.swift": (1, "Login Items sentence: written by hand at the rename"),
        "CollectingStatus.swift": (1, "Login Items sentence: written by hand at the rename"),
        "ManagedAutomation.swift": (1, "names the app by its install location: written at the rename"),
        "WorkspaceStore+Automation.swift": (3, "Login Items sentences and one webhook fact: at the rename"),
        "GlobalHealthBanner.swift": (2, "Login Items sentences: written by hand at the rename"),
        "AutomationView.swift": (3, "a Login Items sentence and two sentences naming the background item"),
        "SchedulesView.swift": (1, "a Login Items sentence"),
    ]

    /// What a use of the name looks like, built from the constant so a new value is scanned too.
    private static func pattern() throws -> NSRegularExpression {
        func escaped(_ text: String) -> String { NSRegularExpression.escapedPattern(for: text) }
        let alternatives = [
            escaped(ProductName.display),
            escaped(ProductName.display.uppercased()),
            "\"" + escaped(ProductName.token) + "\"",
            "<Application>" + escaped(ProductName.token),
            "\"" + escaped(ProductName.token) + " \\\\\\(",
            "(?<=[ \"(])" + escaped(ProductName.token) + "(?=[ \",:)])",
        ]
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
            "use ProductName.display (or .token with no space) in code, or list the file with why")
    }

    func testTheNameIsOneValueWithAnUnspacedForm() {
        XCTAssertFalse(ProductName.display.isEmpty)
        XCTAssertEqual(ProductName.token, ProductName.display.replacingOccurrences(of: " ", with: ""))
        XCTAssertFalse(ProductName.token.contains(" "))
    }

    /// The User-Agent is an identifier on the wire and does not follow the display name.
    func testTheUserAgentIsFixedThroughThree() {
        XCTAssertEqual(ProductName.userAgent, "JamfReports")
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
            "ReportEngine+RunManifest.swift": 1,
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

    /// The catalog holds `%@` where the name goes. The one key that names a past release
    /// (`Jamf Reports 2.9`) is history and stays.
    func testNoCatalogKeyHardCodesTheName() throws {
        let catalog = Self.sources.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Localization/Localizable.xcstrings")
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: catalog))
        let strings = try XCTUnwrap((json as? [String: Any])?["strings"] as? [String: Any])
        let keys = strings.keys.filter {
            $0.contains(ProductName.display) && !$0.contains("Jamf Reports 2.9")
        }
        XCTAssertEqual(keys.sorted(), [], "write the name as \\(ProductName.display) so the key holds %@")
    }
}
