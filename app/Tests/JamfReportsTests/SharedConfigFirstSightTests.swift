import XCTest
@testable import JamfReports

/// What a shared workspace's first sight on this Mac does with the values already in its
/// config.yaml: which wait for a Confirm, which are listed for one acknowledgement, and who
/// caused the first sight.
final class SharedConfigFirstSightTests: XCTestCase {

    private let fileManager = FileManager.default
    private let profile = "firstsight"
    private let pngBytes = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 1, 2, 3])
    private var root: URL!
    private var workspace: URL!
    private var appSupport: URL!
    /// A folder under home, outside the workspace and not a reserved one (the temp folder is).
    private var away: URL!

    override func setUpWithError() throws {
        root = fileManager.temporaryDirectory
            .appendingPathComponent("jrc-first-\(UUID().uuidString.prefix(8))", isDirectory: true)
        workspace = root.appendingPathComponent(profile, isDirectory: true)
        appSupport = root.appendingPathComponent(".app-support", isDirectory: true)
        try fileManager.createDirectory(at: workspace, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: appSupport, withIntermediateDirectories: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
        away = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(
            "jrc-first-away-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try fileManager.createDirectory(at: away, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        unsetenv("JRC_TEST_WORKSPACES_ROOT")
        try? fileManager.removeItem(at: root)
        try? fileManager.removeItem(at: away)
    }

    private func write(_ yaml: String) throws {
        try yaml.write(to: workspace.appendingPathComponent("config.yaml"),
                       atomically: true, encoding: .utf8)
    }

    private func check(persist: Bool = true) -> SharedConfigPin.Check {
        SharedConfigPin.check(profile: profile, appSupport: appSupport, persist: persist)
    }

    private func confirmAll() throws {
        try SharedConfigPin.confirm(
            profile: profile, drifts: check().drifts, appSupport: appSupport)
    }

    // MARK: - branding.logo_path

    private func logoConfig(_ typed: String) throws {
        try write("""
        shared_workspace:
          enabled: true
        branding:
          logo_path: "\(typed)"
        """)
    }

    private func loadedLogo() throws -> Data? {
        let config = try ConfigLoader.load(from: workspace.appendingPathComponent("config.yaml"))
        return ReportLogo.load(from: config, profile: profile, warn: { _ in })
    }

    func testAnAbsoluteLogoOutsideTheWorkspaceWaitsForAConfirmAtFirstSight() throws {
        let png = away.appendingPathComponent("logo.png")
        try pngBytes.write(to: png)
        try logoConfig(png.path)
        let first = check()
        XCTAssertEqual(first.drifts.map(\.key), [.brandingLogoPath])
        XCTAssertEqual(first.pinned?.unconfirmed, [SharedConfigPin.Key.brandingLogoPath.rawValue])
        XCTAssertNil(try loadedLogo(), "a held logo path reads as no logo")
        try confirmAll()
        XCTAssertEqual(try loadedLogo(), pngBytes)
    }

    func testALogoInsideTheWorkspaceIsNotHeldAtFirstSight() throws {
        try pngBytes.write(to: workspace.appendingPathComponent("logo.png"))
        for typed in ["logo.png", workspace.appendingPathComponent("logo.png").path] {
            try? fileManager.removeItem(
                at: SharedConfigPin.storeURL(workspace: profile, appSupport: appSupport)!)
            try logoConfig(typed)
            XCTAssertTrue(check().drifts.isEmpty, typed)
            XCTAssertEqual(try loadedLogo(), pngBytes, typed)
        }
    }
}
