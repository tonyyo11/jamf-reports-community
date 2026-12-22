import XCTest

/// Swift 6.1 (the macOS 15 build) refuses a synchronous `setUp`, `setUpWithError`, `tearDown`
/// or `tearDownWithError` override in a `@MainActor` test class that touches main-actor state:
/// the override is nonisolated there. The host's newer compiler accepts it, so the host suite
/// passes and the macOS 15 build fails later. The cure is the `async throws` form, as
/// `OverviewSectionPreviewTests` writes it.
///
/// A file's count must equal its allowance. The allowances are the sites that existed when
/// this scan landed; a count above one is a new site and a count below one means the allowance
/// is stale, so it can only be lowered or removed, never raised.
final class MainActorSetUpScanTests: XCTestCase {
    private static let tests = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()

    /// A class declared at the left margin: its superclass and whether `@MainActor` marks it.
    private struct Declared {
        let superclass: String
        let mainActor: Bool
        var syncSetUps = 0
    }

    private static let declaration = try! NSRegularExpression(
        pattern: #"^(?:@MainActor\s+)?(?:(?:final|public|internal|open)\s+)*"#
            + #"class\s+(\w+)\s*:\s*(\w+)"#)
    private static let setUpOverride = try! NSRegularExpression(
        pattern: #"^\s+(?:@\w+\s+)*override\s+func\s+"#
            + #"(?:setUp|setUpWithError|tearDown|tearDownWithError)\s*\(\s*\)([^{]*)\{"#)

    private static func groups(_ regex: NSRegularExpression, in line: String) -> [String]? {
        let whole = NSRange(location: 0, length: line.utf16.count)
        guard let match = regex.firstMatch(in: line, range: whole) else { return nil }
        return (1..<match.numberOfRanges).map { index in
            Range(match.range(at: index), in: line).map { String(line[$0]) } ?? ""
        }
    }

    private static func isSynchronousSetUp(_ line: String) -> Bool {
        guard !line.trimmingCharacters(in: .whitespaces).hasPrefix("//"),
              let signature = groups(setUpOverride, in: line)?.first else { return false }
        return !signature.contains("async")
    }

    /// The classes declared at the left margin of one file, each with the synchronous set-up
    /// overrides in its body. A column-0 line that is not a class, an attribute or a comment
    /// ends the class, so a scan that loses its place undercounts and the allowances fail.
    private static func classes(in text: String) -> [String: Declared] {
        var found: [String: Declared] = [:]
        var open: String?
        var attributed = false
        for line in text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init) {
            if let first = line.first, !first.isWhitespace {
                if let parts = groups(declaration, in: line) {
                    found[parts[0]] = Declared(
                        superclass: parts[1],
                        mainActor: attributed || line.contains("@MainActor"))
                    open = line.hasSuffix("}") ? nil : parts[0]
                    attributed = false
                } else if line.hasPrefix("@") {
                    attributed = attributed || line.hasPrefix("@MainActor")
                } else if !line.hasPrefix("//") {
                    open = nil
                    attributed = false
                }
            } else if let name = open, isSynchronousSetUp(line) {
                found[name]?.syncSetUps += 1
            }
        }
        return found
    }

    /// Per file, the synchronous set-up overrides in `XCTestCase` subclasses that are marked
    /// `@MainActor` themselves or through a superclass.
    static func sites(in sources: [(file: String, text: String)]) -> [String: Int] {
        var all: [String: Declared] = [:]
        var fileOf: [String: String] = [:]
        for source in sources {
            for (name, declared) in classes(in: source.text) {
                all[name] = declared
                fileOf[name] = source.file
            }
        }
        func lineage(_ name: String, seen: Set<String> = []) -> [Declared] {
            guard let declared = all[name], !seen.contains(name) else { return [] }
            return [declared] + lineage(declared.superclass, seen: seen.union([name]))
        }
        var found: [String: Int] = [:]
        for (name, declared) in all where declared.syncSetUps > 0 {
            let chain = lineage(name)
            guard chain.last?.superclass == "XCTestCase", chain.contains(where: \.mainActor),
                  let file = fileOf[name] else { continue }
            found[file, default: 0] += declared.syncSetUps
        }
        return found
    }

    private static func testSources() throws -> [(file: String, text: String)] {
        let files = try XCTUnwrap(FileManager.default.enumerator(
            at: tests, includingPropertiesForKeys: nil))
        return try files.compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
            .map { url in
                (String(url.path.dropFirst(tests.path.count + 1)),
                 try String(contentsOf: url, encoding: .utf8))
            }
    }

    /// The scan finds what it is meant to: each of the four methods, a `@MainActor` on the line
    /// above or on the class line, a `@MainActor` base class, and none of the safe forms.
    func testTheScanSeesWhatSwift61Refuses() {
        func count(_ lines: String...) -> [String: Int] {
            Self.sites(in: [("a.swift", lines.joined(separator: "\n"))])
        }
        let marked = "@MainActor"
        let decl = "final class A: XCTestCase {"
        XCTAssertEqual(count(marked, decl, "    override func setUp() {}", "}"), ["a.swift": 1])
        XCTAssertEqual(count(marked + " " + decl, "    override func tearDown() {}", "}"),
                       ["a.swift": 1])
        XCTAssertEqual(
            count(marked, decl, "    override func setUpWithError() throws {", "    }",
                  "    override func tearDownWithError() throws {", "    }", "}"),
            ["a.swift": 2])
        XCTAssertEqual(
            Self.sites(in: [
                ("base.swift", "@MainActor\nclass Base: XCTestCase {\n}"),
                ("sub.swift", "final class Sub: Base {\n    override func setUp() {\n    }\n}"),
            ]), ["sub.swift": 1])
        // A class that is not a test case, or is not main-actor, or a method that is async.
        XCTAssertEqual(
            count(marked, "final class B: Helper {", "    override func setUp() {}", "}"), [:])
        XCTAssertEqual(count(decl, "    override func setUp() {}", "}"), [:])
        XCTAssertEqual(count(marked, decl, "    override func setUp() async throws {", "}"), [:])
        XCTAssertEqual(count(marked, decl, "    override func tearDown() async {", "}"), [:])
        XCTAssertEqual(count(marked, decl, "    // override func setUp() {}", "}"), [:])
        XCTAssertEqual(count(marked, decl, "    func setUp() {}", "}"), [:])
        // The marker belongs to the class it sits above, and a class that ends stays ended.
        XCTAssertEqual(count(marked, decl, "}", "final class C: XCTestCase {",
                             "    override func setUp() {}", "}"), [:])
        XCTAssertEqual(count(marked, "struct S {", "}", "final class C: XCTestCase {",
                             "    override func setUp() {}", "}"), [:])
    }

    /// A walk that visits nothing finds nothing, so the allowances below would hold on a wrong
    /// root: the tree and its main-actor test classes have to be there to be scanned.
    func testTheScanWalksTheTestTree() throws {
        let sources = try Self.testSources()
        XCTAssertGreaterThan(sources.count, 100)
        let marked = sources.filter { $0.text.contains("@MainActor\nfinal class ") }
        XCTAssertGreaterThan(marked.count, 50)
    }

    /// The sites that existed when the scan landed. Lower an entry when a file loses a site and
    /// remove it at zero; never add one: a new set-up in a `@MainActor` class is `async throws`.
    private static let baseline: [String: Int] = [
        "JamfReportsTests/AgentCoverageTests.swift": 2,
        "JamfReportsTests/AnyProfileNameTests.swift": 2,
        "JamfReportsTests/AppUpdateCheckTests.swift": 2,
        "JamfReportsTests/CLIBridgeConfigErrorTextTests.swift": 2,
        "JamfReportsTests/CLIBridgePDFTests.swift": 2,
        "JamfReportsTests/CLIBridgeTightenOnSuccessTests.swift": 2,
        "JamfReportsTests/CLIWorkspaceSeamTests.swift": 2,
        "JamfReportsTests/ChangeLogBuildTests.swift": 2,
        "JamfReportsTests/ChartsConfigStoreTests.swift": 2,
        "JamfReportsTests/CollectRouterChangeLogTests.swift": 2,
        "JamfReportsTests/ComplianceBenchmarksServiceTests.swift": 2,
        "JamfReportsTests/ConfigLinkedRootAppPathTests.swift": 1,
        "JamfReportsTests/DDMBlueprintServiceTests.swift": 2,
        "JamfReportsTests/DeviceDetailStagingTests.swift": 2,
        "JamfReportsTests/DeviceDetailTimeoutTests.swift": 2,
        "JamfReportsTests/Engine/AccountNameReduceOperatorTests.swift": 2,
        "JamfReportsTests/Engine/DeviceScanSheetsTests.swift": 2,
        "JamfReportsTests/Engine/MSCPComplianceSheetsTests.swift": 2,
        "JamfReportsTests/Engine/OSCurrencySheetTests.swift": 2,
        "JamfReportsTests/Engine/PDFExporterTests.swift": 2,
        "JamfReportsTests/Engine/SchoolSummaryTests.swift": 2,
        "JamfReportsTests/EnvironmentProductsReportTests.swift": 1,
        "JamfReportsTests/EnvironmentProfilesGoldenTests.swift": 2,
        "JamfReportsTests/FirstLaunchChooserBehaviorTests.swift": 3,
        "JamfReportsTests/FleetOverviewActiveWorkspaceTests.swift": 2,
        "JamfReportsTests/FleetScopeCaptionTests.swift": 1,
        "JamfReportsTests/FleetScopeDevicesTests.swift": 1,
        "JamfReportsTests/FleetScopeKeptZeroTests.swift": 1,
        "JamfReportsTests/FleetScopeMatchScreensTests.swift": 1,
        "JamfReportsTests/FleetScopeSchoolDefaultOffTests.swift": 2,
        "JamfReportsTests/FleetScopeSchoolTests.swift": 2,
        "JamfReportsTests/FleetScopeScreenBoundaryTests.swift": 1,
        "JamfReportsTests/FleetScopeScreensTests.swift": 1,
        "JamfReportsTests/JamfCLIProbeTests.swift": 2,
        "JamfReportsTests/LatestCopyTests.swift": 2,
        "JamfReportsTests/LinkedWorkspacesRootCallSiteTests.swift": 1,
        "JamfReportsTests/LocalizationLayoutTests.swift": 1,
        "JamfReportsTests/MacSectionFindingsTests.swift": 2,
        "JamfReportsTests/MembershipByKeysTests.swift": 1,
        "JamfReportsTests/MobileListUnreadableSurfacesTests.swift": 1,
        "JamfReportsTests/NewWorkspaceProfilesBlockTests.swift": 2,
        "JamfReportsTests/OnboardingDemoExitTests.swift": 2,
        "JamfReportsTests/OnboardingFlowSignatureGateTests.swift": 1,
        "JamfReportsTests/OnboardingSecretLifecycleTests.swift": 2,
        "JamfReportsTests/OnboardingStartOverTests.swift": 2,
        "JamfReportsTests/OnboardingUnreadableConfigTests.swift": 1,
        "JamfReportsTests/OnboardingWorkspaceConfigTests.swift": 2,
        "JamfReportsTests/OrganizationLevelProfileTests.swift": 2,
        "JamfReportsTests/OutreachJudgedAtTests.swift": 1,
        "JamfReportsTests/OverviewLensRenderTests.swift": 1,
        "JamfReportsTests/PlatformTwinTests.swift": 2,
        "JamfReportsTests/PreviewSnapshotTests.swift": 1,
        "JamfReportsTests/ProfileProductTests.swift": 2,
        "JamfReportsTests/ProfileSlugCaseTests.swift": 2,
        "JamfReportsTests/RootLevelConfinementTests.swift": 2,
        "JamfReportsTests/RunManifestTests.swift": 2,
        "JamfReportsTests/SOFAFeedServiceTests.swift": 2,
        "JamfReportsTests/SalvageAnnotationTests.swift": 2,
        "JamfReportsTests/SchoolWorkspaceTests.swift": 2,
        "JamfReportsTests/SecurityCloudCollectTests.swift": 1,
        "JamfReportsTests/SecurityFleetNotReportedTests.swift": 2,
        "JamfReportsTests/SecurityScoreInputsTests.swift": 2,
        "JamfReportsTests/ServicesQ2Tests.swift": 2,
        "JamfReportsTests/SidebarDeviceCountTests.swift": 2,
        "JamfReportsTests/SourceTimingPinTests.swift": 1,
        "JamfReportsTests/TrendPickerTimingTests.swift": 1,
        "JamfReportsTests/TrendPlatformsTests.swift": 2,
        "JamfReportsTests/TrendStoreDeploymentMetricsTests.swift": 2,
        "JamfReportsTests/TrendStoreMobileMetricsTests.swift": 2,
        "JamfReportsTests/TrendStorePatchRecomputeTests.swift": 2,
        "JamfReportsTests/TrendStoreProtectMetricsTests.swift": 2,
        "JamfReportsTests/UndecodableConfigGUITests.swift": 1,
        "JamfReportsTests/UnmanagedMembershipReviewTests.swift": 1,
        "JamfReportsTests/WorkspaceFolderCreationTests.swift": 1,
        "JamfReportsTests/WorkspaceMenuTests.swift": 2,
        "JamfReportsTests/WorkspaceMigrationTests.swift": 2,
        "JamfReportsTests/WorkspacePermissionInvariantTests.swift": 2,
        "JamfReportsTests/WorkspaceStoreChangeLogTests.swift": 2,
        "JamfReportsTests/WorkspaceStoreMobileCompositionTests.swift": 2,
        "JamfReportsTests/WorkspaceStorePlatformLensTests.swift": 2,
    ]

    func testNoMainActorTestClassGainsASynchronousSetUp() throws {
        let found = Self.sites(in: try Self.testSources())
        let grew = found.filter { $0.value > (Self.baseline[$0.key] ?? 0) }.keys.sorted()
        XCTAssertEqual(grew, [], "A @MainActor test class declares a synchronous setUp, "
            + "setUpWithError, tearDown or tearDownWithError override, which Swift 6.1 refuses "
            + "when it touches main-actor state. Write it `override func setUp() async throws`.")
        let stale = Self.baseline.filter { $0.value > (found[$0.key] ?? 0) }.keys.sorted()
        XCTAssertEqual(stale, [], "These files hold fewer synchronous set-ups than their "
            + "allowance: lower the entry, or remove it at zero.")
    }
}
