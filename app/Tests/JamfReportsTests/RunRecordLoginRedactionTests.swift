import XCTest
@testable import JamfReports

/// The logins a redaction seed hides include the ones this Mac pinned.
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
