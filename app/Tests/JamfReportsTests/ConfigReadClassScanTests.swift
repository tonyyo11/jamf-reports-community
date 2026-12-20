import XCTest

/// An unreadable config.yaml read as an absent one: `try? ConfigLoader.load(` returns nil for
/// both, so a sweep, a send or a figure silently takes its defaults. The readers that fall back
/// by design go through `ConfigLoader.loadBestEffort` (nil, and one warning that names the
/// effect). A count must equal its baseline: above it, route the new site through
/// `loadBestEffort`, or `try` and refuse, and add it here only with the reason it may stay
/// silent; below it, lower the baseline in the same change, so a reintroduced site fails.
final class ConfigReadClassScanTests: XCTestCase {
    private static let sources = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Sources/JamfReports", isDirectory: true)

    /// Sites left on `try?`, each audited 2026-12-19 (a site not listed has none).
    private static let baseline: [String: Int] = [
        // Reports `unreadable: true` to its caller, which says why Trends draws no level.
        "Services/MetricAlertEvaluator.swift": 1,
        // A failed read keeps nothing, the private direction (`keep_account_names`).
        "Services/CLIBridge.swift": 1,
        // A peer workspace is skipped; its own config check reports its file.
        "Services/ConfigDoctorService+Environment.swift": 1,
        // The name falls to the raw `output.file_prefix` when the full decode fails.
        "Services/ExportNaming.swift": 1,
        // The site's comment: a display read, the refresh that acts on it stands down first.
        "Services/RefreshCoordinator.swift": 1,
        // A file the full decode rejects falls to the pin's own reader for the opt-in switch.
        "Services/SharedConfigPin.swift": 1,
        // Reports `unreadable: true` to its caller.
        "Services/WorkspaceStore+FleetOverview.swift": 1,
        // `audit` refuses on its own read; the health strip's collects route on `routingConfig`.
        "Services/WorkspaceStore+Refresh.swift": 2,
        // Screens, covered by the screen round.
        "Views/AuditView.swift": 1,
        "Views/CompliancePostureView.swift": 1,
    ]

    private func counts() throws -> [String: Int] {
        let regex = try NSRegularExpression(pattern: #"try\? ConfigLoader\.(load|loadIfPresent)\("#)
        let walker = try XCTUnwrap(FileManager.default.enumerator(atPath: Self.sources.path))
        var found: [String: Int] = [:]
        for case let relative as String in walker where relative.hasSuffix(".swift") {
            let text = try String(
                contentsOf: Self.sources.appendingPathComponent(relative), encoding: .utf8)
                .split(separator: "\n", omittingEmptySubsequences: false)
                .filter { !$0.drop { $0 == " " }.hasPrefix("//") }
                .joined(separator: "\n")
            let hits = regex.numberOfMatches(
                in: text, range: NSRange(location: 0, length: text.utf16.count))
            if hits > 0 { found[relative] = hits }
        }
        return found
    }

    func testNoSilentConfigReadAppearsOutsideTheBaseline() throws {
        let found = try counts()
        let grown = found.filter { $0.value > Self.baseline[$0.key, default: 0] }
            .map { "\($0.key): \($0.value) (baseline \(Self.baseline[$0.key, default: 0]))" }
            .sorted()
        XCTAssertTrue(
            grown.isEmpty,
            "read config.yaml through ConfigLoader.loadBestEffort, or try and refuse:\n"
                + grown.joined(separator: "\n"))
        let fallen = Self.baseline.filter { found[$0.key, default: 0] < $0.value }
            .map { "\($0.key): \(found[$0.key, default: 0]) (baseline \($0.value))" }
            .sorted()
        XCTAssertTrue(
            fallen.isEmpty,
            "a site was routed: lower its baseline so it cannot come back:\n"
                + fallen.joined(separator: "\n"))
    }
}
