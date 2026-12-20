import Foundation
import XCTest
@testable import JamfReports

/// A config.yaml that is there and does not decode cannot say which products a workspace has;
/// read as "no config" both plan builders listed a Jamf Pro plan for it, while the Source timing
/// run refused it.
final class SourcesUnreadableConfigTests: XCTestCase {
    nonisolated(unsafe) private var root: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("sources-unreadable-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { [root] in try? FileManager.default.removeItem(at: root!) }
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
    }

    override func tearDownWithError() throws {
        unsetenv("JRC_TEST_WORKSPACES_ROOT")
        try super.tearDownWithError()
    }

    private func workspace(_ name: String, config: String?) throws {
        let folder = root.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if let config {
            try config.write(
                to: folder.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
        }
    }

    func testDataSourcesBuildsNoPlanFromAConfigThatDoesNotDecode() throws {
        try workspace("broken", config: "thresholds: [unclosed\n")
        let read = SourcesView.readPlan(profile: "broken", version: nil, skipExpensive: false)
        XCTAssertTrue(read.unreadable)
        XCTAssertNil(read.plan, "a Jamf Pro plan for a file that may say School")
        XCTAssertNil(read.card)
    }

    func testDataSourcesStillBuildsAPlanForNoConfigAndForAReadableOne() throws {
        try workspace("fresh", config: nil)
        try workspace("fine", config: "thresholds:\n  stale_device_days: 30\n")
        for name in ["fresh", "fine"] {
            let read = SourcesView.readPlan(profile: name, version: nil, skipExpensive: false)
            XCTAssertFalse(read.unreadable, name)
            XCTAssertNotNil(read.plan, name)
        }
    }

    func testTheSecurityCloudGateSaysTheConfigCannotBeReadInsteadOfPassingIt() throws {
        try workspace("broken", config: "thresholds: [unclosed\n")
        try workspace("fine", config: "thresholds:\n  stale_device_days: 30\n")
        let broken = SecurityCloudPartView.readGate(
            profile: "broken", version: nil, skipExpensive: false)
        XCTAssertEqual(broken.skipReason, CollectSourcesPlanAssembly.unreadableConfigText)
        let fine = SecurityCloudPartView.readGate(
            profile: "fine", version: nil, skipExpensive: false)
        XCTAssertNotEqual(fine.skipReason, CollectSourcesPlanAssembly.unreadableConfigText)
    }
}
