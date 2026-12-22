import XCTest
@testable import JamfReports

/// `check` on a profile with no folder: a mistyped `--profile` is told to check the spelling, but
/// a custom workspaces folder on a volume that is not mounted leaves no folder for any spelling,
/// and the app never swaps that root for the default (`WorkspaceRootStore.current`). Both lines
/// are asked of the commands themselves, with their output captured, not of the helper alone.
final class CheckMissingWorkspaceTests: XCTestCase {
    /// Points the workspaces root at a folder that exists or one that cannot: under a test the
    /// app's support folder sits inside the root, so a root that is merely absent is created by
    /// the first thing that touches it. A path under a plain file stays missing, as a volume that
    /// is not mounted does.
    private func root(existing: Bool) throws -> URL {
        let top = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("JRC-CheckMissing-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: top, withIntermediateDirectories: true)
        let parent: URL
        if existing {
            parent = top
        } else {
            parent = top.appendingPathComponent("not-a-folder")
            try Data().write(to: parent)
        }
        let workspaces = parent.appendingPathComponent("Jamf-Reports", isDirectory: true)
        if existing {
            try FileManager.default.createDirectory(
                at: workspaces, withIntermediateDirectories: true)
        }
        setenv("JRC_TEST_WORKSPACES_ROOT", workspaces.path, 1)
        addTeardownBlock {
            unsetenv("JRC_TEST_WORKSPACES_ROOT")
            try? FileManager.default.removeItem(at: top)
        }
        return workspaces
    }

    func testCheckSaysTheWorkspacesFolderIsMissingWhenItsRootIsNotThere() throws {
        let workspaces = try root(existing: false)
        for run in [runCheck, runSchoolCheck] {
            var code: Int32 = -1
            let shown = try capturingStandardStreams { code = run("acme") }
            XCTAssertEqual(code, 1, shown)
            XCTAssertTrue(shown.contains("workspaces is not available"), shown)
            XCTAssertTrue(shown.contains("volume is mounted"), shown)
            XCTAssertFalse(shown.contains("spelling"), shown)
            XCTAssertFalse(shown.contains(workspaces.path), "no path in a pasted line: \(shown)")
        }
    }

    func testCheckStillSaysSpellingWhenTheRootIsThere() throws {
        _ = try root(existing: true)
        for run in [runCheck, runSchoolCheck] {
            var code: Int32 = -1
            let shown = try capturingStandardStreams { code = run("acmee") }
            XCTAssertEqual(code, 1, shown)
            XCTAssertTrue(shown.contains("No workspace for profile 'acmee'"), shown)
            XCTAssertTrue(shown.contains("check the spelling of --profile"), shown)
        }
    }

    /// `check --json` reads the doctor's rows, not the text path's line.
    func testTheDoctorSaysTheSameForTheJSONPath() throws {
        let missing = try root(existing: false)
        let gone = try XCTUnwrap(ConfigDoctorService.run(
            profile: "acme", workspaceRoot: missing, includeProbes: false).rows
            .first { $0.id == "config.parse" })
        XCTAssertTrue(gone.detail.contains("workspaces is not available"), gone.detail)
        XCTAssertFalse((gone.hint ?? "").localizedCaseInsensitiveContains("spelling"),
                       gone.hint ?? "")
        let there = try root(existing: true)
        let typo = try XCTUnwrap(ConfigDoctorService.run(
            profile: "acmee", workspaceRoot: there, includeProbes: false).rows
            .first { $0.id == "config.parse" })
        XCTAssertTrue(typo.detail.contains("No workspace for profile 'acmee'"), typo.detail)
    }
}
