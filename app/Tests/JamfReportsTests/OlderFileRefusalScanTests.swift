import XCTest

/// The files that walk dated snapshots of a kind name, at each logged read, whether a file over
/// the limit is that kind's refusal (`record:`). Removing the argument puts back the refusal of a
/// whole kind for one old day. A walker added in a file not listed here is not seen by this scan:
/// a new call that reads older days must say `record:` itself.
final class OlderFileRefusalScanTests: XCTestCase {

    private static let walkers: [String: Int] = [
        "Engine/HtmlReport+Sections.swift": 1,
        "Engine/MSCPChartDataBuilder.swift": 1,
        "Engine/PatchVelocityBuilder.swift": 1,
        "Engine/SnapshotManifest.swift": 1,
        "Services/DiagnosticBundleService.swift": 2,
        "Services/EAParseHealthService.swift": 1,
        "Services/PatchReleaseDateService+Versions.swift": 1,
        "Services/PatchReleaseDateService.swift": 1,
        "Services/PeriodEAReader.swift": 1,
        "Services/ProtectAgentHealthLoader.swift": 1,
        "Services/ReportLibrary.swift": 1,
        "Services/SchoolFleetService.swift": 1,
        "Services/TrendStore+AgentBackfill.swift": 1,
        "Services/TrendStore+MobileBackfill.swift": 1,
        "Services/TrendStore+StaleRecount.swift": 2,
        "Services/TrendStore.swift": 1,
    ]

    func testEveryWalkerOfOlderDatedFilesSaysWhetherItRecords() throws {
        let sources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/JamfReports", isDirectory: true)
        // A logged read whose arguments (one level of nested brackets) include `record:`.
        let call = try NSRegularExpression(
            pattern: #"BoundedFile\.(readLogged|readSnapshotLogged|readLoggedResult)\("#
                + #"(?:[^()]|\([^()]*\))*record:"#)
        for (path, expected) in Self.walkers {
            let text = try String(
                contentsOf: sources.appendingPathComponent(path), encoding: .utf8)
            let found = call.numberOfMatches(
                in: text, range: NSRange(text.startIndex..., in: text))
            XCTAssertEqual(found, expected, "\(path): logged reads that name `record:`")
        }
    }

    /// A walker's `record:` is `false`, a comparison with the kind's newest file, or the
    /// caller's own flag: never the literal `true`, which is the bug the argument exists to end.
    func testNoWalkerPassesTheLiteralTrue() throws {
        let sources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/JamfReports", isDirectory: true)
        let argument = try NSRegularExpression(
            pattern: #"BoundedFile\.(?:readLogged|readSnapshotLogged|readLoggedResult)\("#
                + #"(?:[^()]|\([^()]*\))*?record:\s*([^\n]*)"#)
        var seen = 0
        for path in Self.walkers.keys.sorted() {
            let text = try String(
                contentsOf: sources.appendingPathComponent(path), encoding: .utf8)
            for match in argument.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                let rest = String(text[Range(match.range(at: 1), in: text)!])
                    .trimmingCharacters(in: .whitespaces)
                seen += 1
                XCTAssertTrue(
                    rest.hasPrefix("false") || rest.contains("==") || rest.hasPrefix("record"),
                    "\(path): `record: \(rest)`")
            }
        }
        XCTAssertEqual(seen, Self.walkers.values.reduce(0, +), "every site was read")
    }
}
