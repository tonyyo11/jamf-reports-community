import Foundation
import XCTest
@testable import JamfReports

/// D9: the CLI creates a workspace through `initializeWorkspace` and leaves one owner-only.
@MainActor
final class CLIWorkspaceSeamTests: XCTestCase {
    nonisolated(unsafe) private var root: URL!

    override func setUpWithError() throws {
        // Under the home folder: `scaffold --out` refuses /private/var paths.
        root = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("jrc-seam-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent("Jamf-Reports"), withIntermediateDirectories: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", root.appendingPathComponent("Jamf-Reports").path, 1)
    }

    override func tearDownWithError() throws {
        ProfileAuthMethod.invalidateCache()
        unsetenv("JRC_TEST_WORKSPACES_ROOT")
        try? FileManager.default.removeItem(at: root)
    }

    private func mode(_ url: URL) throws -> Int {
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        return (attrs[.posixPermissions] as? NSNumber)?.intValue ?? -1
    }

    func testFirstCollectCreatesTheWorkspaceAndReadsItsConfig() async throws {
        let config = try await Collect.prepared(profile: "fresh-ws")
        let dir = try XCTUnwrap(ProfileService.workspaceURL(for: "fresh-ws"))
        XCTAssertNotNil(config, "the routing config is re-read after the workspace exists")
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: dir.appendingPathComponent("config.yaml").path))
        XCTAssertEqual(try mode(dir), 0o700)
        XCTAssertEqual(try mode(dir.appendingPathComponent("automation/logs")), 0o700)
    }

    /// D9: the config `ensureWorkspace` writes for a School profile is read back, so the first
    /// collect routes as School, not as Jamf Pro on a nil config.
    func testAFirstCollectOfASchoolProfileRoutesAsSchool() async throws {
        try ProductGuardSeed.seed(profile: "fresh-school", product: "school", in: root)
        let config = try await Collect.prepared(profile: "fresh-school")
        XCTAssertEqual(
            ProfileProductType.detect(from: config, profile: "fresh-school").type, .jamfSchool)
        XCTAssertNil(Collect.refusal(profile: "fresh-school", config: config))
        let dir = try XCTUnwrap(ProfileService.workspaceURL(for: "fresh-school"))
        XCTAssertEqual(try mode(dir), 0o700)
    }

    /// A School login nobody has collected has no config.yaml, so nothing local says it is not a
    /// Jamf Pro one: the check before `prepared` must leave it to the check after, which reads
    /// the School config `ensureWorkspace` writes.
    func testAFirstCollectOfASchoolLoginPassesTheCheckBeforeItsWorkspaceExists() throws {
        try ProductGuardSeed.seed(profile: "fresh-school", product: "school", in: root)
        XCTAssertNil(try routingConfig(profile: "fresh-school"), "no workspace yet")
        XCTAssertNil(
            Collect.refusal(profile: "fresh-school", config: nil, beforeWorkspaceSetup: true))
        XCTAssertNotNil(
            Collect.refusal(profile: "fresh-school", config: nil),
            "the check after the workspace exists still refuses a School login read as Jamf Pro")
    }

    /// Only a School login is let through: another product's login still creates nothing.
    func testAFirstCollectOfAnotherProductsLoginIsRefusedBeforeAnythingIsCreated() throws {
        try ProductGuardSeed.seed(profile: "fresh-protect", product: "protect", in: root)
        try ProductGuardSeed.seed(profile: "fresh-security", product: "security", in: root)
        for profile in ["fresh-protect", "fresh-security"] {
            XCTAssertNotNil(
                Collect.refusal(profile: profile, config: nil, beforeWorkspaceSetup: true), profile)
            XCTAssertNil(ProfileService.workspaceURL(for: profile).flatMap {
                FileManager.default.fileExists(atPath: $0.path) ? $0 : nil
            }, "\(profile) has no folder")
        }
    }

    func testAFirstCollectOfASchoolLoginWithAJamfProConfigIsStillRefused() throws {
        try ProductGuardSeed.seed(profile: "odd-school", product: "school", in: root)
        let dir = try XCTUnwrap(ProfileService.workspaceURL(for: "odd-school"))
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try "jamf_cli:\n  profile: odd-school\n".write(
            to: dir.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
        let config = try XCTUnwrap(try routingConfig(profile: "odd-school"))
        XCTAssertNotNil(
            Collect.refusal(profile: "odd-school", config: config, beforeWorkspaceSetup: true))
    }

    func testScaffoldInsideTheRootUsesTheWorkspaceSeam() async throws {
        let dir = try XCTUnwrap(ProfileService.workspaceURL(for: "scaf-ws"))
        try await Scaffold.parse(["--out", dir.appendingPathComponent("config.yaml").path]).run()
        XCTAssertEqual(try mode(dir), 0o700)
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: dir.appendingPathComponent(".metadata_never_index").path))
        XCTAssertTrue(try String(contentsOf: dir.appendingPathComponent("config.yaml"),
                                 encoding: .utf8).contains("minimal workspace config"))
        let backups = try FileManager.default.contentsOfDirectory(atPath: dir.path)
            .filter { $0.hasPrefix("config.yaml.bak-") }
        XCTAssertEqual(backups, [], "the minimal config initializeWorkspace wrote is not a copy to keep")
    }

    func testScaffoldOutsideTheRootCreatesAnOwnerOnlyFolder() async throws {
        let dir = root.appendingPathComponent("elsewhere/sub", isDirectory: true)
        try await Scaffold.parse(["--out", dir.appendingPathComponent("config.yaml").path]).run()
        XCTAssertEqual(try mode(dir), 0o700)
    }

    func testACLICommandLeavesAWorkspaceOwnerOnly() async throws {
        let dir = try XCTUnwrap(ProfileService.workspaceURL(for: "wide-ws"))
        let file = dir.appendingPathComponent("Generated Reports/r.xlsx")
        try FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o755])
        try Data("x".utf8).write(to: file)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755], ofItemAtPath: dir.path)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
        let lock = TickLock(url: root.appendingPathComponent(".tick.lock"))

        struct Boom: Error {}
        try await CLIRun.exclusively(profile: "wide-ws", lock: lock) { @Sendable () -> Void in }
        XCTAssertEqual(try mode(dir), 0o700)
        XCTAssertEqual(try mode(file), 0o600)

        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
        do { try await CLIRun.exclusively(profile: "wide-ws", lock: lock) { @Sendable () throws -> Void in throw Boom() } }
        catch is Boom {}
        XCTAssertEqual(try mode(file), 0o600, "a failed body is tightened too")
    }
}
