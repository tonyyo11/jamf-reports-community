import Foundation
import XCTest
@testable import JamfReports

/// Files and folders the app writes in a workspace are owner-only (0600, 0700) when they are
/// written, not only after the next permission sweep.
final class WorkspaceFileModeTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        root = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("JRC-Modes-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
        try super.tearDownWithError()
    }

    private func mode(_ url: URL) throws -> Int? {
        try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
    }

    func testStateFilesAndTheirFolderAreOwnerOnly() throws {
        let state = root.appendingPathComponent("jamf-cli-data/state", isDirectory: true)
        let store = StateFileStore(directory: state)
        try store.recordRun(report: "computers", at: Date())
        store.recordDuration(report: "computers", seconds: 4)
        XCTAssertEqual(try mode(state), 0o700)
        XCTAssertEqual(try mode(state.appendingPathComponent("computers.last")), 0o600)
        XCTAssertEqual(try mode(state.appendingPathComponent("computers.took")), 0o600)
    }

    func testAnAutomationMarkerIsOwnerOnly() throws {
        let url = root.appendingPathComponent("automation/.freshness-remediation-last")
        try AutomationStateFile.write(Data("2026-12-02".utf8), to: url)
        XCTAssertEqual(try mode(url), 0o600)
        XCTAssertEqual(try mode(url.deletingLastPathComponent()), 0o700)
    }

    func testAClaimTakenBeforeAnyMarkerMakesAnOwnerOnlyFolder() throws {
        let url = root.appendingPathComponent("automation/.overdue-notify-sending")
        XCTAssertTrue(try AutomationStateFile.claimExclusively(url, staleAfter: 600))
        XCTAssertEqual(try mode(url.deletingLastPathComponent()), 0o700)
    }

    func testTheDailySummaryAndItsFolderAreOwnerOnly() throws {
        let url = root.appendingPathComponent("snapshots/summaries/summary_2026-12-02.json")
        let summary = try JSONDecoder().decode(
            DailySummary.self,
            from: Data(#"{"date":"2026-12-02","totalDevices":1,"source":"jamf-cli"}"#.utf8))
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        XCTAssertTrue(ReportEngine.writeSummaryFile(summary, to: url, onLine: nil))
        XCTAssertEqual(try mode(url), 0o600)
    }

    func testTheDeviceCacheSidecarIsOwnerOnly() throws {
        let cache = root.appendingPathComponent("device-1.json")
        CLIBridge.writeDeviceDetailFreshnessSidecar(for: cache)
        XCTAssertEqual(try mode(cache.appendingPathExtension("meta")), 0o600)
    }
}
