import XCTest
@testable import JamfReports

/// A call that compiles here only while the read is not main-actor isolated: the walkthrough
/// sheet runs it in a detached task, so config.yaml and the data folder are read off the main
/// actor (the sheet is on screen while a share or a synced folder answers).
private func readOffTheMainActor(_ profile: String) -> CollectedEARead {
    CollectedEACandidates.load(profile: profile)
}

@MainActor
final class CSVEAWalkthroughReadTests: XCTestCase {
    private let profile = "walkthroughreadprof"

    private func workspace(config: String) throws {
        let root = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("JRC-WalkRead-\(UUID().uuidString)", isDirectory: true)
        let workspaces = root.appendingPathComponent("Jamf-Reports", isDirectory: true)
        let folder = workspaces.appendingPathComponent(profile, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", workspaces.path, 1)
        addTeardownBlock {
            unsetenv("JRC_TEST_WORKSPACES_ROOT")
            try? FileManager.default.removeItem(at: root)
        }
        try config.write(
            to: folder.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
    }

    func testTheColumnsConfigAlreadyTracksAreTheCustomEAsAndTheAgents() throws {
        try workspace(config: """
            custom_eas:
              - name: Battery
                column: Battery Cycle Count
                type: text
            security_agents:
              - name: Falcon
                column: Falcon Sensor
                connected_value: Connected
            """)
        XCTAssertEqual(CollectedEACandidates.trackedColumns(profile: profile),
                       ["Battery Cycle Count", "Falcon Sensor"])
    }

    func testAConfigThatDoesNotLoadTracksNothing() throws {
        try workspace(config: "thresholds: not-a-mapping\n")
        XCTAssertEqual(CollectedEACandidates.trackedColumns(profile: profile), [])
    }

    func testARefusedDataFolderIsNamedUnreadableNotEmpty() async throws {
        try workspace(config: "jamf_cli:\n  data_dir: \"/etc\"\n")
        let name = profile
        let read = await Task.detached { readOffTheMainActor(name) }.value
        XCTAssertTrue(read.candidates.isEmpty)
        XCTAssertEqual(
            Set(read.unreadable),
            [CollectedEACandidates.valuesKind, CollectedEACandidates.definitionsKind])
    }
}
