import Foundation
import XCTest
@testable import JamfReports

/// `ProfileService.trashLocalWorkspace`: what it answers for a folder that is or is not there,
/// and that a name never reaches outside the workspaces root.
final class ProfileServiceTrashWorkspaceTests: XCTestCase {
    private let fm = FileManager.default

    func test_trashLocalWorkspace_existingDir_removesAndReturnsTrue() throws {
        let root = try temporaryWorkspaceRoot()
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
        defer { unsetenv("JRC_TEST_WORKSPACES_ROOT") }

        let profile = "toctou-test"
        let workspace = try XCTUnwrap(ProfileService.workspaceURL(for: profile))
        try fm.createDirectory(at: workspace, withIntermediateDirectories: true)

        let result = try ProfileService.trashLocalWorkspace(
                profile: profile, trash: { try FileManager.default.removeItem(at: $0) })
        XCTAssertTrue(result)
        XCTAssertFalse(fm.fileExists(atPath: workspace.path))
    }

    func test_trashLocalWorkspace_alreadyRemoved_returnsFalse() throws {
        let root = try temporaryWorkspaceRoot()
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
        defer { unsetenv("JRC_TEST_WORKSPACES_ROOT") }

        // Do not create the workspace directory — it simply doesn't exist.
        let profile = "toctou-absent"
        // Must not throw; must return false to signal "nothing was removed".
        let result = try ProfileService.trashLocalWorkspace(
                profile: profile, trash: { try FileManager.default.removeItem(at: $0) })
        XCTAssertFalse(result)
    }

    func test_trashLocalWorkspace_invalidProfile_throws() {
        XCTAssertThrowsError(try ProfileService.trashLocalWorkspace(
                profile: "evil\nname", trash: { try FileManager.default.removeItem(at: $0) }))
        XCTAssertThrowsError(try ProfileService.trashLocalWorkspace(
                profile: "", trash: { try FileManager.default.removeItem(at: $0) }))
    }

    /// `../<name>` is a valid jamf-cli name from 2.8.3. Its workspace is the folder
    /// `%2E.%2F<name>` inside the root, so removing it never reaches `<name>` beside the root.
    func test_trashLocalWorkspace_traversalShapedName_staysInsideTheRoot() throws {
        let root = try temporaryWorkspaceRoot()
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
        defer { unsetenv("JRC_TEST_WORKSPACES_ROOT") }

        let name = "toctou-sibling-\(UUID().uuidString)"
        let sibling = root.deletingLastPathComponent().appendingPathComponent(name)
        try fm.createDirectory(at: sibling, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: sibling) }

        XCTAssertFalse(try ProfileService.trashLocalWorkspace(
                profile: "../\(name)", trash: { try FileManager.default.removeItem(at: $0) }))
        XCTAssertTrue(fm.fileExists(atPath: sibling.path), "the folder beside the root survives")

        let workspace = try XCTUnwrap(ProfileService.workspaceURL(for: "../\(name)"))
        try fm.createDirectory(at: workspace, withIntermediateDirectories: true)
        XCTAssertTrue(try ProfileService.trashLocalWorkspace(
                profile: "../\(name)", trash: { try FileManager.default.removeItem(at: $0) }))
        XCTAssertTrue(fm.fileExists(atPath: sibling.path))
        XCTAssertFalse(fm.fileExists(atPath: workspace.path))
    }

    // MARK: - Helpers

    private func temporaryWorkspaceRoot() throws -> URL {
        let root = fm.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }
}
