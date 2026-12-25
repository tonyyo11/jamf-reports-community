import XCTest

/// Two shapes of one mistake that came back after review, the reader's language or region
/// changing an answer: a list joined with an English comma in a file that translates its text,
/// and a value from `config.yaml` compared as typed. Both are counted per file against a
/// baseline with its reason; a count may fall, not rise.
///
/// The second sees only a comparison on the same line as the configured value's name, so a value
/// copied into another name first is left to review.
final class RegionAndValueScanTests: XCTestCase {
    private static let sources = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Sources/JamfReports", isDirectory: true)

    private static let commaJoin = #"joined\(separator: ", "\)"#
    private static let translates = #"\bL\(""#
    private static let configured =
        #"\b(trueValue|connectedValue|currentVersions|onValues|offValues)\b"#
    private static let rawOperation = #"\.lowercased\(\)|\.uppercased\(\)|==|!="#
    private static var rawCompare: String {
        "\(configured).*(\(rawOperation))|(\(rawOperation)).*\(configured)"
    }

    private static let unsorted =
        "there on 2026-12-24, screen or English output not yet sorted by the translation step"

    private static let joins: [String: (sites: Int, why: String)] = [
        "Engine/ReportEngine.swift": (10, unsorted),
        "Models/DeviceColumns.swift": (1, unsorted),
        "Models/DevicePlatformBreakdown.swift": (1, unsorted),
        "Models/EnrollmentSafetyNet.swift": (1, unsorted),
        "Models/FleetScopeNote+Text.swift": (3, unsorted),
        "Models/MobileOverviewTile.swift": (2, unsorted),
        "Models/ServerHealth.swift": (3, unsorted),
        "Models/StaleRule.swift": (2, unsorted),
        "Services/CLIBridge.swift": (2, unsorted),
        "Services/CompliancePostureService.swift": (1, unsorted),
        "Services/ConfigDoctorService+Environment.swift": (1, unsorted),
        "Services/ConfigDoctorService+ServerHealth.swift": (1, unsorted),
        "Services/ConfigDoctorService+Values.swift": (5, unsorted),
        "Services/ConfigDoctorService.swift": (6, unsorted),
        "Services/ConfigFileSections.swift": (1, unsorted),
        "Services/ConfigService.swift": (3, unsorted),
        "Services/ExistingCLISetupFlow.swift": (1, unsorted),
        "Services/ExtensionAttributeService.swift": (1, unsorted),
        "Services/LaunchAgentService.swift": (1, unsorted),
        "Services/Localization.swift": (1, unsorted),
        "Services/ProtectBackup.swift": (1, unsorted),
        "Services/SecurityPolicyConfigStore.swift": (2, unsorted),
        "Services/SharedConfigPin.swift": (3, unsorted),
        "Services/SourceTimingService.swift": (1, unsorted),
        "Services/WorkspaceStore+Automation.swift": (2, unsorted),
        "Services/WorkspaceStore.swift": (2, unsorted),
        "Theme/Components.swift": (2, unsorted),
        "Theme/ProvenanceBadge.swift": (1, unsorted),
        "Theme/ReadFailureViews.swift": (1, unsorted),
        "Views/AuditView+Sort.swift": (1, unsorted),
        "Views/AuditView.swift": (1, unsorted),
        "Views/AutomationView.swift": (1, unsorted),
        "Views/BackupsView.swift": (3, unsorted),
        "Views/ConfigView.swift": (2, unsorted),
        "Views/CustomizeView.swift": (1, unsorted),
        "Views/DeviceListText.swift": (2, unsorted),
        "Views/DevicePageView+Scan.swift": (1, unsorted),
        "Views/DuplicateSerialsTable.swift": (3, unsorted),
        "Views/IssuesBlock.swift": (1, unsorted),
        "Views/OverviewSupport.swift": (1, unsorted),
        "Views/ProtectView.swift": (1, unsorted),
        "Views/SecurityPostureView.swift": (2, unsorted),
    ]

    private static let comparisons: [String: (sites: Int, why: String)] = [
        "Models/SecurityPolicy.swift":
            (2, "looks up the normalised text, and `== true` reads the lookup"),
        "Services/ConfigDoctorService.swift":
            (1, "asks whether a true value is set; the `==` is on the type"),
        "Services/ConfigEAAdopter.swift": (1, "the `==` is on the proposal's type"),
        "Services/ConfigService.swift":
            (2, "writes the typed value back as it is; the `==` is on the type"),
        "Services/SecurityAgentCoverage.swift":
            (1, "`== true` reads the answer of `SecurityAgentCheck`"),
    ]

    /// Numbers of the lines that match `pattern`, comment lines left out.
    static func lines(_ pattern: String, in source: String) -> [Int] {
        source.components(separatedBy: "\n").enumerated().filter { _, line in
            !line.drop { $0 == " " }.hasPrefix("//")
                && line.range(of: pattern, options: .regularExpression) != nil
        }.map { $0.offset + 1 }
    }

    /// Matching lines per Swift file whose text passes `include`.
    private func found(
        _ pattern: String, where include: (String) -> Bool = { _ in true }
    ) throws -> [String: [Int]] {
        let walker = try XCTUnwrap(FileManager.default.enumerator(atPath: Self.sources.path))
        var found: [String: [Int]] = [:]
        for case let path as String in walker where path.hasSuffix(".swift") {
            let text = try String(
                contentsOf: Self.sources.appendingPathComponent(path), encoding: .utf8)
            guard include(text) else { continue }
            let lines = Self.lines(pattern, in: text)
            if !lines.isEmpty { found[path] = lines }
        }
        return found
    }

    private func assertNoGrowth(
        _ found: [String: [Int]], _ baseline: [String: (sites: Int, why: String)],
        _ advice: String, file: StaticString = #filePath, line: UInt = #line
    ) {
        XCTAssertFalse(found.isEmpty, "the scan matched nothing", file: file, line: line)
        for (path, lines) in found.sorted(by: { $0.key < $1.key }) {
            let allowed = baseline[path]?.sites ?? 0
            guard lines.count > allowed else { continue }
            let at = lines.map(String.init).joined(separator: ", ")
            XCTFail("app/Sources/JamfReports/\(path), lines \(at) "
                    + "(found \(lines.count), allowed \(allowed)): \(advice)",
                    file: file, line: line)
        }
    }

    func testNoNewCommaJoinAppearsInATranslatedFile() throws {
        assertNoGrowth(
            try found(Self.commaJoin) {
                $0.range(of: Self.translates, options: .regularExpression) != nil
            },
            Self.joins, "Join through `Localization.joined` or `joinedNarrow`.")
    }

    func testNoConfiguredValueIsComparedRaw() throws {
        assertNoGrowth(
            try found(Self.rawCompare), Self.comparisons,
            "Compare a configured value through the normalising call, `String.comparisonForm` "
                + "(trimmed, folded for both forms of i), never raw.")
    }

    /// A pattern that matched nothing would pass both scans.
    func testEachPatternMatchesABadLineAndNotTheSeam() {
        for bad in [#"Text(names.joined(separator: ", "))"#] {
            XCTAssertEqual(Self.lines(Self.commaJoin, in: bad), [1], bad)
        }
        XCTAssertEqual(Self.lines(Self.commaJoin, in: "Localization.joinedNarrow(names)"), [])
        for bad in ["let wanted = ea.trueValue?.lowercased()",
                    "if value == agent.connectedValue {",
                    "ea.currentVersions?.map { $0.uppercased() }"] {
            XCTAssertEqual(Self.lines(Self.rawCompare, in: bad), [1], bad)
        }
        XCTAssertEqual(
            Self.lines(Self.rawCompare, in: #"let w = (ea.trueValue ?? "true").comparisonForm"#),
            [])
    }
}
