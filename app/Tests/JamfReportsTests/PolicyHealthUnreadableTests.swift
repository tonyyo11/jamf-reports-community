import XCTest
@testable import JamfReports

/// A Policy & Profile Health read that did not happen (a refused data folder, a linked kind
/// folder, a damaged file) is not "no policy data yet": the loader says so in `loadError`, and
/// the screen shows the error card, or a banner over the rows that did read (review checklist
/// class 16; `DDMBlueprintUnreadableTests` is the model).
@MainActor
final class PolicyHealthUnreadableTests: XCTestCase {
    private let profile = "unreadablepolicyprof"

    private struct Fixture {
        let dataDir: URL
        var policyDir: URL { dataDir.appendingPathComponent("policy-status", isDirectory: true) }
        var profileDir: URL { dataDir.appendingPathComponent("profile-status", isDirectory: true) }
        let policy: URL
        let profiles: URL
    }

    private func fixture(dataDir: String = "jamf-cli-data") throws -> Fixture {
        let root = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("JRC-UnreadablePolicy-\(UUID().uuidString)", isDirectory: true)
        let workspaces = root.appendingPathComponent("Jamf-Reports", isDirectory: true)
        let workspace = workspaces.appendingPathComponent(profile, isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", workspaces.path, 1)
        addTeardownBlock {
            unsetenv("JRC_TEST_WORKSPACES_ROOT")
            try? FileManager.default.removeItem(at: root)
        }
        try "jamf_cli:\n  data_dir: \"\(dataDir)\"\n".write(
            to: workspace.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
        let data = workspace.appendingPathComponent("jamf-cli-data", isDirectory: true)
        let at = Date().addingTimeInterval(-3600)
        let policy = try GoldenFleetWorkspace.writeSnapshot(
            kind: "policy-status", dataDir: data, at: at,
            rows: [["summary": ["total_policies": 25, "enabled": 20, "disabled": 5,
                                "config_findings": 1, "warnings": 1, "info": 0],
                    "config_findings": [["severity": "warning", "policy": "FileVault",
                                         "policy_id": "124", "check": "no_scope",
                                         "detail": "Policy has no scope"]]]])
        let profiles = try GoldenFleetWorkspace.writeSnapshot(
            kind: "profile-status", dataDir: data, at: at,
            rows: [["summary": ["total_errors": 12, "unique_profiles": 1, "unique_devices": 9,
                                "days": 30],
                    "failures": [["device_type": "Computer", "name": "Security Baseline",
                                  "id": "103", "errors": 12, "devices": 9,
                                  "last_error": "2026-06-10", "top_error": "Payload rejected"]]]])
        return Fixture(dataDir: data, policy: policy, profiles: profiles)
    }

    func testAFolderThatReadsIsNotAFailure() throws {
        _ = try fixture()
        let snapshot = PolicyHealthService.load(profile: profile)
        XCTAssertNil(snapshot.loadError)
        XCTAssertEqual(snapshot.summary?.totalPolicies, 25)
        XCTAssertEqual(snapshot.profiles.count, 1)
    }

    func testNothingCollectedIsStillNoDataYet() throws {
        let made = try fixture()
        try FileManager.default.removeItem(at: made.policyDir)
        try FileManager.default.removeItem(at: made.profileDir)
        XCTAssertEqual(PolicyHealthService.load(profile: profile), .empty)
        XCTAssertNil(PolicyHealthService.load(profile: profile).loadError)
        XCTAssertEqual(PolicyHealthService.load(profile: "noworkspacepolicy"), .empty)
    }

    func testARefusedDataFolderIsAFailureNotNoDataYet() throws {
        _ = try fixture(dataDir: "/etc")
        let snapshot = PolicyHealthService.load(profile: profile)
        XCTAssertEqual(snapshot.loadError, .folderNotUsed)
        XCTAssertFalse(snapshot.hasData)
        XCTAssertNotEqual(snapshot, .empty, "a refusal is not the empty snapshot")
    }

    func testALinkedKindFolderIsAFailureAndTheOtherKindStillReads() throws {
        let made = try fixture()
        let real = made.dataDir.appendingPathComponent("elsewhere", isDirectory: true)
        try FileManager.default.moveItem(at: made.policyDir, to: real)
        try FileManager.default.createSymbolicLink(at: made.policyDir, withDestinationURL: real)
        let snapshot = PolicyHealthService.load(profile: profile)
        XCTAssertEqual(snapshot.loadError, .folderNotUsed)
        XCTAssertNil(snapshot.summary, "the linked folder is not read")
        XCTAssertEqual(snapshot.unreadableKinds, ["policy-status"])
        XCTAssertEqual(snapshot.profiles.count, 1, "the other kind folder still is")
        XCTAssertTrue(snapshot.hasData)
    }

    func testBothKindFoldersLinkedIsAFailureWithNothingToShow() throws {
        let made = try fixture()
        let elsewhere = made.dataDir.appendingPathComponent("elsewhere", isDirectory: true)
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        for dir in [made.policyDir, made.profileDir] {
            try FileManager.default.removeItem(at: dir)
            try FileManager.default.createSymbolicLink(at: dir, withDestinationURL: elsewhere)
        }
        let snapshot = PolicyHealthService.load(profile: profile)
        XCTAssertEqual(snapshot.loadError, .folderNotUsed)
        XCTAssertFalse(snapshot.hasData)
    }

    /// A file that is there and does not decode names itself; the other file's rows still show.
    func testADamagedFileNamesItselfAndKeepsTheOtherFilesRows() throws {
        let made = try fixture()
        try Data("{ not json".utf8).write(to: made.policy)
        let snapshot = PolicyHealthService.load(profile: profile)
        XCTAssertEqual(snapshot.loadError, .damaged(made.policy.lastPathComponent))
        XCTAssertNil(snapshot.summary)
        XCTAssertEqual(snapshot.unreadableKinds, ["policy-status"])
        XCTAssertEqual(snapshot.profiles.count, 1)
        XCTAssertTrue(snapshot.hasData, "what was read still shows")
        XCTAssertTrue(PolicyHealthService.text(for: snapshot.loadError ?? .unreadable)
            .contains(made.policy.lastPathComponent))
    }

    /// The half beside a damaged one that was never collected is empty, not unread: the Profiles
    /// tab keeps its "no profile data yet" state, the Policies tab says the file could not be read.
    func testAnUncollectedHalfBesideADamagedOneIsNotUnread() throws {
        let made = try fixture()
        try Data("{ not json".utf8).write(to: made.policy)
        try FileManager.default.removeItem(at: made.profiles)
        let snapshot = PolicyHealthService.load(profile: profile)
        XCTAssertEqual(snapshot.unreadableKinds, ["policy-status"])
        XCTAssertFalse(snapshot.unreadableKinds.contains("profile-status"))
        XCTAssertFalse(snapshot.hasProfileData)
    }

    /// The screen's decision per tab: the damaged half says so, the half with figures shows
    /// them, the half never collected stays the "no data yet" state.
    func testEachTabShowsFiguresAnUnreadLineOrTheEmptyState() throws {
        let made = try fixture()
        try Data("{ not json".utf8).write(to: made.policy)
        let damaged = PolicyHealthService.load(profile: profile)
        XCTAssertEqual(PolicyProfileView.content(of: damaged, .policies), .unread)
        XCTAssertEqual(PolicyProfileView.content(of: damaged, .profiles), .figures)

        try FileManager.default.removeItem(at: made.profiles)
        let policyOnlyDamaged = PolicyHealthService.load(profile: profile)
        XCTAssertEqual(PolicyProfileView.content(of: policyOnlyDamaged, .profiles), .empty)

        XCTAssertEqual(PolicyProfileView.content(of: .empty, .policies), .empty)
        XCTAssertEqual(PolicyProfileView.content(of: .empty, .profiles), .empty)
    }

    /// A file that is there and did not read has no date, so a "never" chip would sit beside the
    /// banner that says it could not be read.
    func testAnUnreadFileGetsNoNeverChip() throws {
        let made = try fixture()
        XCTAssertEqual(
            PolicyProfileView.expectedFreshnessKinds(PolicyHealthService.load(profile: profile)),
            ["policy-status", "profile-status"])
        try Data("{ not json".utf8).write(to: made.policy)
        XCTAssertEqual(
            PolicyProfileView.expectedFreshnessKinds(PolicyHealthService.load(profile: profile)),
            ["profile-status"])
    }

    func testBothFilesDamagedLeavesNothingToShowAndAFailure() throws {
        let made = try fixture()
        try Data("{ not json".utf8).write(to: made.policy)
        try Data("{ not json".utf8).write(to: made.profiles)
        let snapshot = PolicyHealthService.load(profile: profile)
        XCTAssertFalse(snapshot.hasData)
        XCTAssertNotNil(snapshot.loadError)
        XCTAssertEqual(snapshot.unreadableKinds.sorted(), ["policy-status", "profile-status"])
        XCTAssertNotEqual(snapshot, .empty)
    }

    /// The file name comes from a folder a peer can write; the sentence shows it as display
    /// text, with no control character in it.
    func testADamagedFilesNameIsShownAsDisplayText() throws {
        let made = try fixture()
        try FileManager.default.removeItem(at: made.policy)
        try FileManager.default.removeItem(at: made.profileDir)
        let url = made.policyDir.appendingPathComponent("policy-status_1\u{1B}[31m.json")
        try Data("{ not json".utf8).write(to: url)
        let snapshot = PolicyHealthService.load(dataDir: made.dataDir)
        guard case .damaged(let shown)? = snapshot.loadError else {
            return XCTFail("a damaged file names itself: \(String(describing: snapshot.loadError))")
        }
        XCTAssertFalse(shown.unicodeScalars.contains { $0.value < 0x20 }, shown)
        XCTAssertTrue(shown.hasPrefix("policy-status_1"), shown)
    }

    /// The Groups screen counts policies with no scope from the policy file; a damaged one is
    /// no count, never a count of 0.
    func testTheGroupsScreensUnscopedCountDoesNotReadADamagedPolicyFileAsZero() throws {
        let made = try fixture()
        XCTAssertNotNil(PolicyHealthService.load(policyURL: made.policy, profileURL: nil))
        try Data("{ not json".utf8).write(to: made.policy)
        XCTAssertNil(PolicyHealthService.load(policyURL: made.policy, profileURL: nil))
    }

    func testAFileNamedNullIsStillAnEmptyOneNotDamage() throws {
        let made = try fixture()
        try Data("null".utf8).write(to: made.policy)
        let snapshot = PolicyHealthService.load(profile: profile)
        XCTAssertNil(snapshot.loadError)
        XCTAssertNil(snapshot.summary)
        XCTAssertEqual(snapshot.profiles.count, 1)
    }

    func testEveryFailureHasASentenceThatNamesThePolicySnapshot() {
        let cases: [PostureReadFailure] = [
            .configUnreadable, .folderNotUsed, .damaged("policy-status_2026-12-20.json"),
            .unreadable,
        ]
        for failure in cases {
            let text = PolicyHealthService.text(for: failure)
            XCTAssertTrue(text.contains("policy or profile snapshot"), text)
        }
    }
}
