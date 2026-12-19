import Foundation
import XCTest
@testable import JamfReports

/// `check` and `school-check` run through the real `runCheck` / `runSchoolCheck` from
/// `HeadlessRun.swift`, in a workspaces root of their own.
final class CLISubcommandTests: XCTestCase {
    nonisolated(unsafe) private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("cli-subcommand-\(UUID().uuidString)", isDirectory: true)
        let workspaces = root.appendingPathComponent("Jamf-Reports", isDirectory: true)
        try FileManager.default.createDirectory(at: workspaces, withIntermediateDirectories: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", workspaces.path, 1)
    }

    override func tearDownWithError() throws {
        unsetenv("JRC_TEST_WORKSPACES_ROOT")
        try? FileManager.default.removeItem(at: root)
    }

    private func workspace(_ slug: String, config: String) throws {
        let dir = try XCTUnwrap(ProfileService.workspaceURL(for: slug))
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try config.write(
            to: dir.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
    }

    // MARK: - check

    func testCheckInvalidProfileExits1() {
        XCTAssertEqual(runCheck(profile: "INVALID PROFILE!!!"), 1)
    }

    func testCheckMissingConfigExits1() {
        XCTAssertEqual(runCheck(profile: "no-such-workspace"), 1)
    }

    // MARK: - school-check

    func testSchoolCheckInvalidProfileExits1() {
        XCTAssertEqual(runSchoolCheck(profile: "INVALID!!!"), 1)
    }

    func testSchoolCheckMissingConfigExits1() {
        XCTAssertEqual(runSchoolCheck(profile: "no-such-workspace"), 1)
    }

    /// Before this, a Jamf Pro workspace printed a [miss] line per School kind and exited 0.
    func testSchoolCheckRefusesAWorkspaceThatIsNotJamfSchool() throws {
        try workspace("pro-ws", config: "jamf_cli:\n  profile: pro-ws\n")
        XCTAssertEqual(runSchoolCheck(profile: "pro-ws"), 1)
    }

    /// school-check listed blueprints as missing on a profile without Platform fields, which
    /// collect skips on purpose.
    func testSchoolSnapshotLinesSkipBlueprintsWithoutPlatformFields() {
        let blueprints = ReportEngine.schoolBlueprintsKind
        let without = schoolSnapshotLines(
            profile: "school-ws", installedVersion: "1.38.0",
            platformFieldsMissing: true) { $0 != blueprints }
        XCTAssertEqual(without.filter { !$0.hasPrefix("[ok]") }, [
            "[skip] snapshot \(blueprints): the School profile has no Platform API fields"])
        let with = schoolSnapshotLines(
            profile: "school-ws", installedVersion: "1.38.0",
            platformFieldsMissing: false) { $0 != blueprints }
        XCTAssertEqual(with.filter { !$0.hasPrefix("[ok]") }, [
            "[miss] snapshot \(blueprints): missing"])
        XCTAssertEqual(with.count, ReportEngine.schoolCommandMatrix(profile: "school-ws").count)
    }

    /// A jamf-cli before 1.38.0 never collects user groups, so their missing snapshot is a skip.
    func testSchoolSnapshotLinesSkipUserGroupsBelowTheirJamfCLI() {
        let kind = SchoolFleetService.userGroupsKind
        for version in ["1.37.0", nil] {
            let lines = schoolSnapshotLines(
                profile: "school-ws", installedVersion: version,
                platformFieldsMissing: false) { $0 != kind }
            XCTAssertEqual(lines.filter { !$0.hasPrefix("[ok]") }, [
                "[skip] snapshot \(kind): needs jamf-cli 1.38.0 or later"])
        }
        let current = schoolSnapshotLines(
            profile: "school-ws", installedVersion: "1.38.0",
            platformFieldsMissing: false) { $0 != kind }
        XCTAssertEqual(current.filter { !$0.hasPrefix("[ok]") }, ["[miss] snapshot \(kind): missing"])
    }

    /// `school-check` reads the installed jamf-cli itself: below 1.38.0 a missing user-groups
    /// snapshot is a skip, not a miss.
    func testSchoolCheckLinesReadTheInstalledJamfCLI() throws {
        let saved = JamfCLIInstaller.installedVersionProbe
        JamfCLIInstaller.installedVersionProbe = { "1.37.0" }
        addTeardownBlock { JamfCLIInstaller.installedVersionProbe = saved }
        let lines = schoolCheckLines(
            profile: "school-ws", dataDir: try WorkspacePaths.dataDir(for: "school-ws"))
        XCTAssertTrue(lines.contains(
            "[skip] snapshot \(SchoolFleetService.userGroupsKind): needs jamf-cli 1.38.0 or later"),
            "\(lines)")
    }

    func testSchoolCheckPassesAJamfSchoolWorkspace() throws {
        try workspace("school-ws", config: "school_cli:\n  enabled: true\n  profile: school-ws\n")
        XCTAssertEqual(runSchoolCheck(profile: "school-ws"), 0)
    }
}
