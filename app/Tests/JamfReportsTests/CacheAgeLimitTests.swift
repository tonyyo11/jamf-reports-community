import XCTest
@testable import JamfReports

/// A config that did not load judges snapshots by the 168-hour default, never by "no limit",
/// and a screen can tell an unreadable file from an absent one.
final class CacheAgeLimitTests: XCTestCase {

    private let fileManager = FileManager.default
    private var root: URL!

    override func setUpWithError() throws {
        root = fileManager.temporaryDirectory
            .appendingPathComponent("jrc-age-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
    }

    override func tearDownWithError() throws {
        unsetenv("JRC_TEST_WORKSPACES_ROOT")
        try? fileManager.removeItem(at: root)
    }

    private func write(_ yaml: String?, profile: String) throws {
        let folder = try XCTUnwrap(ProfileService.workspaceURL(for: profile))
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        if let yaml {
            try yaml.write(
                to: folder.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
        }
    }

    func testNoConfigIsTheDefaultLimit() {
        XCTAssertEqual(ReportConfig.cacheAgeHours(nil), 168)
    }

    func testConfiguredLimitIsKept() throws {
        let config = try ConfigLoader.loadFromString("jamf_cli:\n  max_cache_age_hours: 24\n")
        XCTAssertEqual(ReportConfig.cacheAgeHours(config), 24)
    }

    func testAbsentFileIsNotUnreadable() throws {
        try write(nil, profile: "absent")
        let read = ConfigLoader.read(profile: "absent")
        XCTAssertNil(read.config)
        XCTAssertFalse(read.unreadable)
    }

    func testFileThatDoesNotLoadIsUnreadableAndGetsTheDefault() throws {
        try write("jamf_cli: [unclosed\n  - : :\n", profile: "broken")
        let read = ConfigLoader.read(profile: "broken")
        XCTAssertNil(read.config)
        XCTAssertTrue(read.unreadable)
        XCTAssertEqual(ReportConfig.cacheAgeHours(read.config), 168)
    }

    func testJamfCliBlockWithoutTheKeyIsTheDefaultAndZeroIsKept() throws {
        let bare = try ConfigLoader.loadFromString("jamf_cli:\n  profile: p\n")
        XCTAssertEqual(ReportConfig.cacheAgeHours(bare), JamfCLIConfig.defaultMaxCacheAgeHours)
        let unlimited = try ConfigLoader.loadFromString("jamf_cli:\n  max_cache_age_hours: 0\n")
        XCTAssertEqual(ReportConfig.cacheAgeHours(unlimited), 0)
    }

    func testFleetSourceDefaultFollowsTheOneDefault() {
        XCTAssertEqual(
            FleetDeviceStore.Source(
                workspace: "w", demoMode: false, school: false, protect: false
            ).maxCacheAgeHours, JamfCLIConfig.defaultMaxCacheAgeHours)
    }
}
