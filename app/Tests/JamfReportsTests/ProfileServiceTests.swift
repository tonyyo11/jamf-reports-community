import Foundation
import XCTest
@testable import JamfReports

final class ProfileServiceTests: XCTestCase {
    func testProfileSlugValidationAcceptsSupportedShape() {
        // S-03 (PR-3, 2026-05-15): `.` is no longer a permitted
        // character in profile slugs — it caused ambiguous LaunchAgent
        // label parsing in `LaunchAgentService.profileAndSlug`.
        let valid = [
            "a",
            "0",
            "dummy",
            "fixture-edu",
            "school-test",
            "profile_01",
            "tenant-1-prod",
            // jamf-cli profile names are free text and often capitalised.
            "Dummy",
            "Acme-Dev-API",
        ]

        for profile in valid {
            XCTAssertTrue(ProfileService.isValid(profile), profile)
        }
    }

    func testProfileSlugValidationRejectsBadInput() {
        let invalid = ["", "dummy\nprofile", "dummy\tprofile", " dummy", "dummy ", "\u{7F}dummy"]
        for profile in invalid {
            XCTAssertFalse(ProfileService.isValid(profile), profile)
        }
    }

    /// Everything else jamf-cli accepts is usable from 2.8.3 (paths and labels encode it);
    /// S-03's dotted names included, since labels no longer carry a raw `.`.
    func testProfileSlugValidationAcceptsWhatJamfCLIAccepts() {
        let valid = [
            "Dümmy", "Ｄummy", "dummy profile", "dummy/profile", "../dummy", "-dummy", ".dummy",
            "_dummy", "dummy$", "dummy:profile", "school.test", "tenant-1.prod", "a.b.c",
        ]
        for profile in valid {
            XCTAssertTrue(ProfileService.isValid(profile), profile)
        }
    }

    func testWorkspaceURLResolvesValidSlugUnderWorkspaceRoot() throws {
        let root = try temporaryWorkspaceRoot()

        try withTemporaryWorkspaceRoot(root) {
            let workspace = try XCTUnwrap(ProfileService.workspaceURL(for: "dummy-profile-1"))
            let expected = root.appendingPathComponent("dummy-profile-1", isDirectory: true)

            XCTAssertEqual(workspace, expected)
        }
    }

    func testWorkspaceURLReturnsNilForInvalidSlug() throws {
        let root = try temporaryWorkspaceRoot()

        try withTemporaryWorkspaceRoot(root) {
            XCTAssertNil(ProfileService.workspaceURL(for: " dummy"))
            XCTAssertNil(ProfileService.workspaceURL(for: "dummy\tprofile"))
            XCTAssertNil(ProfileService.workspaceURL(for: ""))
            XCTAssertEqual(
                ProfileService.workspaceURL(for: "dummy profile")?.lastPathComponent,
                "dummy profile"
            )
        }
    }

    // MARK: - Run-time exclusion (--exclude-profiles)

    func testParseExclusionsTrimsAndValidates() {
        XCTAssertEqual(ProfileService.parseExclusions("dummy, lighthouse ,"), ["dummy", "lighthouse"])
        XCTAssertEqual(ProfileService.parseExclusions(nil), [])
        XCTAssertEqual(ProfileService.parseExclusions(""), [])
        XCTAssertEqual(ProfileService.parseExclusions("Dummy,ok-1,a.b,a b"),
                       ["Dummy", "ok-1", "a.b", "a b"])
        // A comma inside a name is written %2C (a percent sign %25); a stray % stays as is.
        XCTAssertEqual(ProfileService.parseExclusions("a%2Cb, 100%25 ,50%"), ["a,b", "100%", "50%"])
        XCTAssertEqual(ProfileService.parseExclusions("ok,a%0Ab"), ["ok"],
                       "a line break is dropped")
    }

    func testApplyingExclusionsDropsOnlyNamedProfiles() {
        let profiles = ["alpha", "beta", "dummy"].map {
            JamfCLIProfile(name: $0, url: "(local)", schedules: 0, status: .idle)
        }
        let kept = ProfileService.applyingExclusions(profiles, excluding: ["dummy"])
        XCTAssertEqual(kept.map(\.name), ["alpha", "beta"])
    }

    func testApplyingExclusionsEmptySetIsIdentity() {
        let profiles = ["alpha", "beta"].map {
            JamfCLIProfile(name: $0, url: "(local)", schedules: 0, status: .idle)
        }
        XCTAssertEqual(
            ProfileService.applyingExclusions(profiles, excluding: []).map(\.name),
            ["alpha", "beta"]
        )
    }

    // MARK: - API scope tests

    func testScopeDefaultsToLimitedWhenNothingPersisted() {
        let store = makeSuiteStore()
        XCTAssertEqual(ProfileService.scope(for: "dummy", store: store), .limited)
    }

    func testSetScopeThenScopeRoundTrips() {
        let store = makeSuiteStore()
        ProfileService.setScope(.fullAdmin, for: "dummy", store: store)
        XCTAssertEqual(ProfileService.scope(for: "dummy", store: store), .fullAdmin)
    }

    func testSetScopeLimitedRoundTrips() {
        let store = makeSuiteStore()
        ProfileService.setScope(.fullAdmin, for: "dummy", store: store)
        ProfileService.setScope(.limited, for: "dummy", store: store)
        XCTAssertEqual(ProfileService.scope(for: "dummy", store: store), .limited)
    }

    func testScopeRejectsInvalidSlug() {
        let store = makeSuiteStore()
        // setScope silently no-ops; scope returns .limited for the same bad slug
        ProfileService.setScope(.fullAdmin, for: "evil\nname", store: store)
        XCTAssertEqual(ProfileService.scope(for: "evil\nname", store: store), .limited)
    }

    func testTwoProfilesHaveIndependentScopeStorage() {
        let store = makeSuiteStore()
        ProfileService.setScope(.fullAdmin, for: "tenant-a", store: store)
        ProfileService.setScope(.limited,   for: "tenant-b", store: store)
        XCTAssertEqual(ProfileService.scope(for: "tenant-a", store: store), .fullAdmin)
        XCTAssertEqual(ProfileService.scope(for: "tenant-b", store: store), .limited)
    }

    /// Returns a throwaway `UserDefaults` suite backed by a unique suiteName so
    /// tests never touch the real `.standard` suite.
    private func makeSuiteStore() -> UserDefaults {
        let suiteName = "com.jamfreports.tests.\(UUID().uuidString)"
        let store = UserDefaults(suiteName: suiteName)!
        addTeardownBlock {
            UserDefaults().removePersistentDomain(forName: suiteName)
        }
        return store
    }

    // MARK: - Change log removal

    /// A workspace folder with a change log of its own in the root's app-support folder.
    private func workspaceWithLog(_ profile: String) throws -> (workspace: URL, folder: URL) {
        let workspace = try XCTUnwrap(ProfileService.workspaceURL(for: profile))
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        let dataDir = try WorkspacePaths.dataDir(for: profile)
        try FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true)
        var edits = ChangeLogEdits()
        edits.add["2026-12-11"] = [
            .day(DayLine(d: "2026-12-11", s: .jamfProComputer, st: .baseline, by: .collect,
                         file: "f.json"))
        ]
        try ChangeLogStore(dataDir: dataDir, workspace: profile).apply(edits)
        let folder = AppSupport.directory()
            .appendingPathComponent("change-log", isDirectory: true)
            .appendingPathComponent(PerMacStoreKey.forDataDir(dataDir), isDirectory: true)
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.path), "log was written")
        return (workspace, folder)
    }

    func testTrashRemovesThatWorkspacesChangeLogOnly() throws {
        let root = try temporaryWorkspaceRoot()
        try withTemporaryWorkspaceRoot(root) {
            let mine = try workspaceWithLog("mine")
            let other = try workspaceWithLog("other")
            XCTAssertTrue(try ProfileService.trashLocalWorkspace(profile: "mine") { _ in })
            XCTAssertFalse(FileManager.default.fileExists(atPath: mine.folder.path))
            XCTAssertTrue(FileManager.default.fileExists(atPath: other.folder.path))
        }
    }

    func testRemoveRemovesThatWorkspacesChangeLogOnly() throws {
        let root = try temporaryWorkspaceRoot()
        try withTemporaryWorkspaceRoot(root) {
            let mine = try workspaceWithLog("mine")
            let other = try workspaceWithLog("other")
            XCTAssertTrue(try ProfileService.removeLocalWorkspace(profile: "mine"))
            XCTAssertFalse(FileManager.default.fileExists(atPath: mine.workspace.path))
            XCTAssertFalse(FileManager.default.fileExists(atPath: mine.folder.path))
            XCTAssertTrue(FileManager.default.fileExists(atPath: other.folder.path))
        }
    }

    /// The saved Source timing result goes with the workspace when no closure is injected:
    /// the defaults of both removals call `SourceTimingService.remove`.
    func testBothRemovalsRetireTheSavedSourceTimingResultByDefault() throws {
        let root = try temporaryWorkspaceRoot()
        try withTemporaryWorkspaceRoot(root) {
            let record = SourceTiming(
                startedAt: Date(timeIntervalSince1970: 1_800_000_000), jamfCLIVersion: "1.38.0",
                commands: [])
            for name in ["gone-removed", "gone-trashed"] {
                let workspace = try XCTUnwrap(ProfileService.workspaceURL(for: name))
                try FileManager.default.createDirectory(
                    at: workspace, withIntermediateDirectories: true)
                let url = try SourceTimingService.fileURL(profile: name)
                try FileManager.default.createDirectory(
                    at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try SourceTiming.encoder().encode(record).write(to: url)
                addTeardownBlock { try? SourceTimingService.remove(profile: name) }
                XCTAssertEqual(SourceTimingService.load(profile: name), .result(record))
            }
            XCTAssertTrue(try ProfileService.removeLocalWorkspace(profile: "gone-removed"))
            XCTAssertTrue(try ProfileService.trashLocalWorkspace(
                profile: "gone-trashed", trash: { try FileManager.default.removeItem(at: $0) }))
            XCTAssertEqual(SourceTimingService.load(profile: "gone-removed"), .none)
            XCTAssertEqual(SourceTimingService.load(profile: "gone-trashed"), .none)
        }
    }

    func testMissingLogIsNotAnError() throws {
        let root = try temporaryWorkspaceRoot()
        try withTemporaryWorkspaceRoot(root) {
            let workspace = try XCTUnwrap(ProfileService.workspaceURL(for: "bare"))
            try FileManager.default.createDirectory(
                at: workspace, withIntermediateDirectories: true)
            XCTAssertTrue(try ProfileService.removeLocalWorkspace(profile: "bare"))
            XCTAssertFalse(FileManager.default.fileExists(atPath: workspace.path))
        }
    }

    func testLogRemovalFailureDoesNotStopTheRemoval() throws {
        let root = try temporaryWorkspaceRoot()
        try withTemporaryWorkspaceRoot(root) {
            let mine = try workspaceWithLog("mine")
            // A read-only parent makes the log folder's removal fail.
            let parent = mine.folder.deletingLastPathComponent().path
            try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: parent)
            defer {
                try? FileManager.default.setAttributes(
                    [.posixPermissions: 0o700], ofItemAtPath: parent)
            }
            XCTAssertTrue(try ProfileService.removeLocalWorkspace(profile: "mine"))
            XCTAssertFalse(FileManager.default.fileExists(atPath: mine.workspace.path))
            XCTAssertTrue(FileManager.default.fileExists(atPath: mine.folder.path),
                          "the failed log removal left the log; the workspace still went")
        }
    }

    private func temporaryWorkspaceRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }

    private func withTemporaryWorkspaceRoot<T>(_ root: URL, body: () throws -> T) throws -> T {
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
        defer { unsetenv("JRC_TEST_WORKSPACES_ROOT") }
        return try body()
    }
}
