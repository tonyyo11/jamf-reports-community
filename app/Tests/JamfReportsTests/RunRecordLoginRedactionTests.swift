import XCTest
@testable import JamfReports

/// A run record on a shared workspace is read by the other Macs, so the logins a workspace's
/// products use besides its own are hidden where the record is written, whatever their length
/// and whether the word is one the logs use.
final class RunRecordLoginRedactionTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-record-login-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        root = folder
        setenv("JRC_TEST_WORKSPACES_ROOT", folder.path, 1)
    }

    override func tearDownWithError() throws {
        unsetenv("JRC_TEST_WORKSPACES_ROOT")
        try super.tearDownWithError()
    }

    /// The text of a finished record holding `lines`, in a workspace `ws-name` whose config.yaml
    /// is `config`.
    private func record(_ lines: [String], config: String) throws -> String {
        let workspace = root.appendingPathComponent("ws-name", isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        try config.write(
            to: workspace.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
        let label = CLIRunSignals.cliLabel(
            workspace: try XCTUnwrap(WorkspaceID("ws-name")), kind: .collect)
        let recorder = try XCTUnwrap(ScheduledRunRecorder(workspace: workspace, label: label))
        lines.forEach(recorder.record)
        recorder.finish(outcome: .ok, exitCode: 0)
        return try String(contentsOf: recorder.logURL, encoding: .utf8)
    }

    private let threeCharacterAndLogWords = """
        profiles:
          jamf_pro: ws-name
          platform: abc
          protect: collect
          security_cloud: exit

        """

    func testALoginIsHiddenWhateverItsLengthOrWord() throws {
        let text = try record(
            [
                "[info] collecting patch-software for abc",
                "[info] collecting protect-alerts for collect",
                "[error] profile 'exit' not found",
                "[info] running protect collect for collect",
            ], config: threeCharacterAndLogWords)

        XCTAssertFalse(text.contains("for abc"), text)
        XCTAssertFalse(text.contains("for collect"), text)
        XCTAssertFalse(text.contains("'exit'"), text)
        XCTAssertTrue(text.contains("[info] collecting patch-software for REDACTED_LOGIN"), text)
        XCTAssertTrue(text.contains("collecting protect-alerts for REDACTED_LOGIN"), text)
    }

    /// The marker, the workspace's own name and a longer word are not a login.
    func testMarkersTheWorkspaceNameAndLongerWordsStay() throws {
        let text = try record(
            ["[info] collecting jamf-cli snapshots for ws-name", "[partial] abcdef did not land"],
            config: threeCharacterAndLogWords)

        XCTAssertTrue(text.contains("[info] collecting jamf-cli snapshots for ws-name"), text)
        XCTAssertTrue(text.contains("[partial] abcdef did not land"), text)
    }

    /// Run History reads the footer's exit code and duration, so a login named `exit` or
    /// `after` must not rewrite it.
    func testTheFooterStillReadsWhenALoginIsOneOfItsWords() throws {
        let text = try record([], config: threeCharacterAndLogWords)

        let footer = try XCTUnwrap(RunHistoryService.footer(in: text), text)
        XCTAssertEqual(footer.exitCode, 0)
    }

    /// A pinned login that config.yaml no longer names is still the one this Mac uses.
    func testAPinnedLoginTheFileNoLongerNamesIsSeeded() throws {
        let workspace = root.appendingPathComponent("ws-name", isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        try "profiles:\n  jamf_pro: ws-name\n".write(
            to: workspace.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
        let appSupport = root.appendingPathComponent(".app-support", isDirectory: true)
        try FileManager.default.createDirectory(at: appSupport, withIntermediateDirectories: true)
        let pin = try XCTUnwrap(SharedConfigPin.current(
            fromYAML: "profiles:\n  jamf_pro: ws-name\n  protect: pinned-protect\n",
            profile: "ws-name"))
        try SharedConfigPin.save(pin, profile: "ws-name", appSupport: appSupport)

        let logins = EnvironmentProfiles.read(workspace: "ws-name")
            .seedLogins(workspace: "ws-name")

        XCTAssertTrue(logins.contains("pinned-protect"), "\(logins)")
    }
}
