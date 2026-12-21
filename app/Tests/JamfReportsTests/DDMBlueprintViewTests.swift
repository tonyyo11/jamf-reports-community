import XCTest
import SwiftUI
@testable import JamfReports

/// Tests for ``DDMBlueprintView``. The view's `body` is not directly
/// testable, so these tests exercise the pure ``decideLockState(...)``
/// state machine the body switches on, plus the row-sorting helpers
/// the table sections use.
@MainActor
final class DDMBlueprintViewTests: XCTestCase {

    func testInstantiatesInDemoMode() {
        let workspace = WorkspaceStore()
        workspace.profile = "test"
        workspace.demoMode = true
        _ = DDMBlueprintView().environment(workspace)
    }

    func testInstantiatesOutsideDemoMode() {
        let workspace = WorkspaceStore()
        workspace.profile = "test"
        workspace.demoMode = false
        _ = DDMBlueprintView().environment(workspace)
    }

    // MARK: - decideLockState semantics

    private func decide(demo: Bool = false, platform: Bool = true,
                        platformData: Bool = false, deviceData: Bool = false, enabled: Int = 0,
                        deviceSnapshot: Bool = false) -> DDMBlueprintView.LockState {
        DDMBlueprintView.decideLockState(
            isDemoMode: demo, platformAvailable: platform,
            hasPlatformData: platformData, hasDeviceData: deviceData, ddmEnabledCount: enabled,
            hasDeviceSnapshot: deviceSnapshot)
    }

    private func decide(unreadable: Bool, platform: Bool = false, platformData: Bool = false,
                        deviceData: Bool = false, enabled: Int = 0,
                        deviceSnapshot: Bool = false) -> DDMBlueprintView.LockState {
        DDMBlueprintView.decideLockState(
            isDemoMode: false, platformAvailable: platform,
            hasPlatformData: platformData, hasDeviceData: deviceData, ddmEnabledCount: enabled,
            hasDeviceSnapshot: deviceSnapshot, deviceUnreadable: unreadable)
    }

    /// An unreadable per-device read is neither "no snapshots yet" nor the Platform gate.
    func testAnUnreadableReadIsNeitherNoSnapshotsNorLocked() {
        XCTAssertEqual(decide(unreadable: true), .unreadable,
                       "no Platform profile and nothing read: not 'Platform API profile required'")
        XCTAssertEqual(decide(unreadable: true, platform: true), .unreadable,
                       "a Platform profile and nothing read: not 'No DDM snapshots yet'")
        XCTAssertEqual(decide(unreadable: true, enabled: 6, deviceSnapshot: true), .unreadable)
    }

    /// Data that was read still shows, and a readable folder keeps both earlier outcomes.
    func testReadDataStillUnlocksAndAReadableEmptyKeepsThePlatformGate() {
        XCTAssertEqual(decide(unreadable: true, deviceData: true), .unlockedWithData)
        XCTAssertEqual(decide(unreadable: true, platform: true, platformData: true),
                       .unlockedWithData)
        XCTAssertEqual(decide(unreadable: false), .locked, "the Platform gate stands")
        XCTAssertEqual(decide(unreadable: false, platform: true), .unlockedNoData)
    }

    func testDemoModeIsNeverUnreadable() {
        XCTAssertEqual(
            DDMBlueprintView.decideLockState(
                isDemoMode: true, platformAvailable: false, hasPlatformData: false,
                hasDeviceData: false, ddmEnabledCount: 0, hasDeviceSnapshot: false,
                deviceUnreadable: true), .unlockedNoData)
    }

    func testTheUnreadableInputComesFromTheSnapshotOrANilCount() {
        let none: (enabled: Int, total: Int)? = (0, 0)
        XCTAssertFalse(DDMBlueprintView.deviceDataUnreadable(.empty, fleetCounts: none),
                       "never collected is not a failed read")
        XCTAssertTrue(DDMBlueprintView.deviceDataUnreadable(.unreadable, fleetCounts: none))
        XCTAssertTrue(DDMBlueprintView.deviceDataUnreadable(.empty, fleetCounts: nil),
                      "an unreadable computers file is unknown, not zero")
    }

    func testLockedOnlyWhenNoInputExists() {
        XCTAssertEqual(decide(platform: false), .locked)
        XCTAssertEqual(decide(platform: true), .unlockedNoData,
                       "a platform profile with no snapshots yet is empty, not locked")
    }

    func testPerDeviceSnapshotUnlocksAnOnPremProfile() {
        XCTAssertEqual(
            decide(platform: false, deviceData: true), .unlockedWithData)
    }

    func testDDMEnabledCountAloneUnlocksToEmpty() {
        XCTAssertEqual(decide(platform: false, enabled: 6), .unlockedNoData,
                       "inventory says DDM is on; the scan has not run yet")
    }

    func testEmptyDeviceSnapshotUnlocksToEmptyNotLocked() {
        XCTAssertEqual(
            decide(platform: false, deviceSnapshot: true), .unlockedNoData,
            "the scan ran and found no DDM-enabled Macs — that's an empty result, not locked")
    }

    func testPlatformDataNeedsTheCapabilityProbeAndNothingElse() {
        XCTAssertEqual(decide(platform: false, platformData: true), .locked)
        XCTAssertEqual(decide(platform: true, platformData: true), .unlockedWithData)
    }

    func testDemoModeBypassesGates() {
        XCTAssertEqual(
            decide(demo: true, platform: false, platformData: true),
            .unlockedWithData)
        XCTAssertEqual(decide(demo: true, platform: false), .unlockedNoData)
    }

    // MARK: - showsPlatformSections

    func testShowsPlatformSectionsRequiresBothPlatformPathAndData() {
        XCTAssertFalse(DDMBlueprintView.showsPlatformSections(
            platformPath: false, hasPlatformData: true),
            "a snapshot left over from an earlier Platform profile must not render on a profile that is not one")
        XCTAssertTrue(DDMBlueprintView.showsPlatformSections(
            platformPath: true, hasPlatformData: true))
    }

    func testACountThatIsMissingReadsAsADashNotZero() {
        XCTAssertEqual(DDMBlueprintView.countText(9, "ok"), "9 ok")
        XCTAssertEqual(DDMBlueprintView.countText(0, "failed"), "0 failed")
        XCTAssertEqual(DDMBlueprintView.countText(nil, "ok"), "\u{2014} ok")
        XCTAssertEqual(DDMBlueprintView.countText(nil, "pending"), "\u{2014} pending")
    }

    // MARK: - Sort helpers

    func testBlueprintsSortFailedFirstThenPendingThenName() {
        let input: [DDMBlueprintService.Snapshot.Blueprint] = [
            .init(name: "Bravo", state: "DEPLOYED", scope: 10, steps: 1,
                  succeeded: 9, failed: 0, pending: 5),
            .init(name: "Alpha", state: "DEPLOYED", scope: 10, steps: 1,
                  succeeded: 9, failed: 0, pending: 0),
            .init(name: "Charlie", state: "DEPLOYED", scope: 10, steps: 1,
                  succeeded: 5, failed: 3, pending: 0),
        ]
        let sorted = DDMBlueprintView.sortedBlueprints(input)
        XCTAssertEqual(sorted.map(\.name), ["Charlie", "Bravo", "Alpha"],
                       "Failures sort first, then pending, then name")
    }

    func testDeclarationsSortUnsuccessfulFirstThenSource() {
        let input: [DDMBlueprintService.Snapshot.Declaration] = [
            .init(source: "Beta", type: "blueprint", declarations: 1,
                  devices: 1, successful: 1, unsuccessful: 0),
            .init(source: "Alpha", type: "blueprint", declarations: 1,
                  devices: 1, successful: 0, unsuccessful: 5),
            .init(source: "Gamma", type: "blueprint", declarations: 1,
                  devices: 1, successful: 0, unsuccessful: 5),
        ]
        let sorted = DDMBlueprintView.sortedDeclarations(input)
        XCTAssertEqual(sorted.map(\.source), ["Alpha", "Gamma", "Beta"],
                       "Unsuccessful sort first, then source name")
    }
}
