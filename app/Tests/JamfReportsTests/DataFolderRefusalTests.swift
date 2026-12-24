import SwiftUI
import XCTest
@testable import JamfReports

/// A `jamf_cli.data_dir` the path rules refuse is never swapped for `<workspace>/jamf-cli-data`:
/// each reader reads nothing, even with snapshots sitting in the default folder.
@MainActor
final class DataFolderRefusalTests: XCTestCase {
    private let profile = "refuseddataprof"

    /// A refused folder fails before any file is looked for, so the Audit banner for a failed
    /// read cannot say a snapshot "exists": that claim holds for neither a refused folder nor
    /// (always) a damaged file.
    func testTheAuditBannersForAFailedReadClaimNoSnapshot() throws {
        let source = try String(
            contentsOf: URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent()
                .appendingPathComponent("Sources/JamfReports/Views/AuditView.swift"),
            encoding: .utf8)
        XCTAssertFalse(source.contains("snapshot exists but couldn't be read"))
        XCTAssertTrue(source.contains("Couldn't read the duplicate-serials data"))
        XCTAssertTrue(source.contains("Couldn't read the mdm-command-health data"))
    }

    private func workspace(dataDir: String) throws -> URL {
        let root = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("JRC-Refused-\(UUID().uuidString)", isDirectory: true)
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
        // A snapshot in the default folder, which a fallback would have read.
        let computers = workspace.appendingPathComponent("jamf-cli-data/computers", isDirectory: true)
        try FileManager.default.createDirectory(at: computers, withIntermediateDirectories: true)
        try Data(#"[{"id":"1","general":{"name":"Planted"}}]"#.utf8).write(
            to: computers.appendingPathComponent("computers_20261101T060000.json"))
        return workspace
    }

    private func store() -> WorkspaceStore {
        let store = WorkspaceStore(demoMode: false, tickerRegistrar: StubTickerRegistrar())
        store.profile = profile
        return store
    }

    /// A profile with no workspace is not a refused folder.
    func testNoWorkspaceIsNotARefusedFolder() {
        let none = AuditView.heldSnapshots("../escape")
        XCTAssertFalse(none.audit || none.platform || none.hygiene)
        XCTAssertNil(none.refused)
    }

    /// The screens send the reader to Config Doctor for why, so it has to say.
    func testConfigDoctorSaysWhyTheDataFolderIsRefused() throws {
        func row() -> DoctorRow? {
            ConfigDoctorService.run(profile: profile, includeProbes: false)
                .rows.first { $0.id == "config.value.jamf_cli.data_dir" }
        }
        _ = try workspace(dataDir: "jamf-cli-data")
        XCTAssertNil(row())
        _ = try workspace(dataDir: "/etc")
        let refused = try XCTUnwrap(row())
        XCTAssertEqual(refused.severity, .warn)
        XCTAssertTrue(
            refused.detail.contains("that folder is reserved by macOS or holds credentials"),
            refused.detail)
        XCTAssertEqual(refused.hint?.contains("allow_absolute_paths"), true)
        _ = try workspace(dataDir: "../outside")
        XCTAssertEqual(
            row()?.detail.contains("a relative path must stay inside the workspace"), true)
    }

    /// A refused folder is findings nobody could read, not an audit or analysis never run.
    func testTheAuditSaysTheFolderIsRefusedAndNotThatNothingRan() async throws {
        _ = try workspace(dataDir: "/etc")
        let refused = SourcesView.dataFolderNotUsedText(.folderNotUsed)
        for (tab, header) in [(0, "Last audit: not read"), (1, "Last analysis: not read")] {
            let text = try await AccessibilityTree.text(
                of: AuditView(selectedTab: tab).environment(store()), showing: header)
            XCTAssertTrue(text.contains { $0.contains(refused) }, "\(tab): \(text)")
            XCTAssertTrue(text.contains { $0.contains(header) }, "\(tab): \(text)")
            for claim in ["No audit findings yet", "No unused groups identified"] {
                XCTAssertFalse(text.contains { $0.contains(claim) }, "\(tab): \(text)")
            }
        }
    }

    /// The collect refuses the same folder, so the screen names the setting and offers none.
    private func assertNamesTheFolderAndOffersNoCollect(_ view: some View) async throws {
        _ = try workspace(dataDir: "/etc")
        let text = try await AccessibilityTree.text(
            of: view.environment(store()), showing: "Data folder not read")
        XCTAssertTrue(text.contains { $0.contains("Data folder not read") }, "\(text)")
        XCTAssertTrue(text.contains { $0.contains("jamf_cli.data_dir is not used") }, "\(text)")
        XCTAssertFalse(text.contains { $0.contains("Collect now") }, "\(text)")
    }

    func testOutreachOffersNoCollectForARefusedFolder() async throws {
        try await assertNamesTheFolderAndOffersNoCollect(OutreachView())
    }

    func testPatchOffersNoCollectForARefusedFolder() async throws {
        try await assertNamesTheFolderAndOffersNoCollect(PatchView())
    }

    func testUpdatesOffersNoCollectForARefusedFolder() async throws {
        try await assertNamesTheFolderAndOffersNoCollect(UpdatesView())
    }

    func testRefusedDataFolderReadsNothingFromTheDefaultFolder() throws {
        _ = try workspace(dataDir: "/etc")
        XCTAssertThrowsError(try WorkspacePaths.dataDir(for: profile), "a system folder is refused")

        let inventory = DeviceInventoryService.load(profile: profile, demoMode: false)
        XCTAssertTrue(inventory.devices.isEmpty, "the planted default-folder Mac is not read")
        XCTAssertEqual(inventory.warnings.filter { $0.hasPrefix("jamf_cli.data_dir is not used: ") }
                        .count, 1, "\(inventory.warnings)")
        XCTAssertFalse(inventory.warnings.contains { $0.contains("/etc") }, "never the typed value")
        XCTAssertTrue(DeviceInventoryService.sourceDates(profile: profile, demoMode: false).isEmpty)
        XCTAssertNil(DeviceInventoryService.cachedComputerRecordsSplit(profile: profile))

        XCTAssertTrue(SourcesView.newestSnapshots(kinds: ["computers"], profile: profile).isEmpty)
    }

    /// Outreach has its own empty state: a refused folder is not "none collected".
    func testARefusedFolderIsNotNoInventoryOnOutreach() throws {
        _ = try workspace(dataDir: "/etc")
        let snapshot = StaleDeviceService.snapshot(profile: profile, demoMode: false)
        XCTAssertTrue(snapshot.notRead?.hasPrefix("jamf_cli.data_dir is not used: ") ?? false,
                      "\(snapshot.unreadable)")
    }

    /// A refused data folder is a read that did not happen: the three loaders that own an
    /// unreadable state say so, instead of "nothing detected", and the fleet DDM count is
    /// unknown, not zero. A profile with no workspace has collected nothing.
    func testARefusedFolderRoutesDDMBlueprintsToUnreadableNotToLockedOrEmpty() throws {
        _ = try workspace(dataDir: "/etc")
        let unreadable = DDMBlueprintView.deviceDataUnreadable(
            DDMDeviceStatusService.load(profile: profile),
            fleetCounts: DDMDeviceStatusService.fleetDDMCounts(profile: profile))
        XCTAssertTrue(unreadable)
        for platform in [false, true] {
            XCTAssertEqual(
                DDMBlueprintView.decideLockState(
                    isDemoMode: false, platformAvailable: platform, hasPlatformData: false,
                    hasDeviceData: false, ddmEnabledCount: 0, hasDeviceSnapshot: false,
                    deviceUnreadable: unreadable), .unreadable, "platform: \(platform)")
        }
    }

    func testRefusedDataFolderReadsAsUnreadableNotAsNothingDetected() throws {
        _ = try workspace(dataDir: "/etc")
        XCTAssertTrue(DuplicateSerialService.load(profile: profile).readFailed)
        XCTAssertTrue(MDMCommandHealthService.load(profile: profile).readFailed)
        XCTAssertTrue(DDMDeviceStatusService.load(profile: profile).readFailed)
        XCTAssertNil(DDMDeviceStatusService.fleetDDMCounts(profile: profile))
        // The mSCP baselines come from the same folder: a refused one is not "no results yet",
        // which would hand the screen to the proxy as if nothing had been collected.
        let baselines = [
            ComplianceBaselineConfig(name: "STIG", failuresCountColumn: "stig", ruleCount: nil)]
        XCTAssertTrue(
            MSCPComplianceService.loadChecked(profile: profile, baselines: baselines).unreadable)

        let none = "noworkspaceprof"
        XCTAssertFalse(
            MSCPComplianceService.loadChecked(profile: none, baselines: baselines).unreadable)
        XCTAssertFalse(DuplicateSerialService.load(profile: none).readFailed)
        XCTAssertFalse(MDMCommandHealthService.load(profile: none).readFailed)
        XCTAssertFalse(DDMDeviceStatusService.load(profile: none).readFailed)
        XCTAssertEqual(DDMDeviceStatusService.fleetDDMCounts(profile: none)?.total, 0)
    }

    /// The Patch Compliance and OS Updates loaders: a refused folder is a summary and a scan that
    /// could not be read, which the screens say apart from "No patch data yet", and a profile
    /// with no workspace is still a collect never run.
    func testARefusedDataFolderIsUnreadableToPatchComplianceAndOSUpdates() throws {
        _ = try workspace(dataDir: "/etc")
        let patch = PatchStatusService.load(profile: profile)
        XCTAssertTrue(patch.summaryUnreadable)
        XCTAssertTrue(patch.failuresUnreadable)
        XCTAssertEqual(PatchView.emptyTitle(patch), "Patch status could not be read")
        let update = UpdateStatusService.load(profile: profile)
        XCTAssertTrue(update.summaryUnreadable)
        XCTAssertTrue(update.scanFailuresUnreadable)
        XCTAssertEqual(UpdatesView.screenState(update), .summaryUnreadable)

        let none = "noworkspaceprof"
        XCTAssertFalse(PatchStatusService.load(profile: none).summaryUnreadable)
        XCTAssertEqual(PatchView.emptyTitle(PatchStatusService.load(profile: none)),
                       "No patch data yet")
        let unrun = UpdateStatusService.load(profile: none)
        XCTAssertFalse(unrun.summaryUnreadable)
        XCTAssertEqual(UpdatesView.screenState(unrun), .neverCollected)

        // A valid name with no folder yet reads an empty folder; a name `WorkspaceID` refuses is
        // no workspace at all, and the loaders' `hasWorkspace` guard is what keeps it "never
        // collected" instead of a refused folder.
        for invalid in ["", "../escape"] {
            XCTAssertFalse(PatchStatusService.load(profile: invalid).summaryUnreadable, invalid)
            XCTAssertFalse(UpdateStatusService.load(profile: invalid).summaryUnreadable, invalid)
        }
    }

    /// The School and Mobile screens: a refused folder is lists that could not be read, not a
    /// product that collected nothing.
    func testARefusedDataFolderIsUnreadableToTheSchoolAndMobileScreens() throws {
        _ = try workspace(dataDir: "/etc")
        let school = SchoolFleetService.load(profile: profile)
        XCTAssertTrue(school.unreadable.contains(SchoolFleetService.devicesKind))
        XCTAssertFalse(school.nothingCollected)
        XCTAssertFalse(school.hasCollectedSnapshot, "a refused folder proves no collect")
        XCTAssertNotNil(SchoolDeviceHealth(school, scanTurnedOff: false))
        XCTAssertTrue(MobileFleetService.load(profile: profile).inventoryUnreadable)

        for none in ["noworkspaceprof", "../escape"] {
            XCTAssertTrue(SchoolFleetService.load(profile: none).nothingCollected, none)
            XCTAssertFalse(MobileFleetService.load(profile: none).inventoryUnreadable, none)
        }
    }

    func testTheDefaultDataFolderIsNotReadAsUnreadable() throws {
        _ = try workspace(dataDir: "jamf-cli-data")
        XCTAssertFalse(PatchStatusService.load(profile: profile).summaryUnreadable)
        XCTAssertFalse(UpdateStatusService.load(profile: profile).summaryUnreadable)
        XCTAssertFalse(DuplicateSerialService.load(profile: profile).readFailed)
        XCTAssertFalse(MDMCommandHealthService.load(profile: profile).readFailed)
        XCTAssertFalse(DDMDeviceStatusService.load(profile: profile).readFailed)
        XCTAssertEqual(DDMDeviceStatusService.fleetDDMCounts(profile: profile)?.total, 1)
    }

    /// The Data Sources date and the inventory's collected date are the stamp in the file name,
    /// and a manifest or a `.partial` file beside it is not a newer snapshot.
    func testTheNewestSnapshotIsDatedByItsStampAndSkipsAManifest() throws {
        let workspace = try workspace(dataDir: "jamf-cli-data")
        let computers = workspace.appendingPathComponent("jamf-cli-data/computers")
        try Data("{}".utf8).write(to: computers.appendingPathComponent(SnapshotManifest.fileName))
        try Data("[]".utf8).write(
            to: computers.appendingPathComponent("computers_20261102T060000.json.partial"))
        let stamp = try XCTUnwrap(CloudStorage.snapshotTimestamp(stem: "computers_20261101T060000"))

        XCTAssertEqual(
            SourcesView.newestSnapshots(kinds: ["computers"], profile: profile)["computers"], stamp)
        let inventory = DeviceInventoryService.load(profile: profile, demoMode: false)
        XCTAssertEqual(inventory.generatedDate, stamp)
    }

    /// Across a kind's old and new folder names the stamp in a name still beats a file time:
    /// the Data Sources date is the one the inventory's picker would take.
    func testAStampedSnapshotBeatsAnUnstampedOneUnderAnOlderFolderName() throws {
        let workspace = try workspace(dataDir: "jamf-cli-data")
        let older = workspace.appendingPathComponent("jamf-cli-data/computers-list")
        try FileManager.default.createDirectory(at: older, withIntermediateDirectories: true)
        let unstamped = older.appendingPathComponent("computers-list.json")
        try Data("[]".utf8).write(to: unstamped)
        let stamp = try XCTUnwrap(CloudStorage.snapshotTimestamp(stem: "computers_20261101T060000"))
        try FileManager.default.setAttributes(
            [.modificationDate: stamp.addingTimeInterval(10 * 86_400)],
            ofItemAtPath: unstamped.path)

        XCTAssertEqual(
            SourcesView.newestSnapshots(kinds: ["computers"], profile: profile)["computers"], stamp)
        XCTAssertEqual(
            DeviceInventoryService.load(profile: profile, demoMode: false).generatedDate, stamp)
    }

    /// The same workspace with the default data folder reads the Mac, so the test above is
    /// about the refusal, not a broken fixture.
    func testTheDefaultDataFolderStillReads() throws {
        _ = try workspace(dataDir: "jamf-cli-data")
        let inventory = DeviceInventoryService.load(profile: profile, demoMode: false)
        XCTAssertEqual(inventory.devices.count, 1)
        XCTAssertFalse(SourcesView.newestSnapshots(kinds: ["computers"], profile: profile).isEmpty)
    }

    /// The device-detail cache's old fixed folder is read only beside a data folder that
    /// resolved, never under a refused one.
    func testTheLegacyDeviceCacheIsNotReadUnderARefusedDataFolder() async throws {
        let workspace = try workspace(dataDir: "/etc")
        let legacy = workspace.appendingPathComponent("jamf-cli-data/devices", isDirectory: true)
        try FileManager.default.createDirectory(at: legacy, withIntermediateDirectories: true)
        try Data(#"{"general":{"name":"Planted"}}"#.utf8)
            .write(to: legacy.appendingPathComponent(deviceCacheFilename("C02TEST")))
        let profile = self.profile
        let result = await CLIBridge().singleDeviceDetail(
            profile: profile, deviceID: "C02TEST", cacheSubdir: "devices",
            jamfCLIArgs: { ["pro", "device", $0] }, locateJamfCLI: { nil })
        XCTAssertNil(result, "the planted legacy cache is not read")
    }

    /// The three Trends backfills leave the summaries as recorded under a refused data folder,
    /// with a mobile snapshot in the default folder that a fallback would have read.
    func testTheTrendsBackfillsLeaveSummariesAsRecorded() throws {
        let workspace = try workspace(dataDir: "/etc")
        let config = "jamf_cli:\n  data_dir: \"/etc\"\nsecurity_agents:\n  - name: \"EDR\"\n"
            + "    column: \"EDR\"\n    connected_value: \"Running\"\n"
        try config.write(to: workspace.appendingPathComponent("config.yaml"), atomically: true,
                         encoding: .utf8)
        let mobile = workspace.appendingPathComponent(
            "jamf-cli-data/mobile-devices-list", isDirectory: true)
        try FileManager.default.createDirectory(at: mobile, withIntermediateDirectories: true)
        try Data(#"[{"general":{"managed":true},"hardware":{"model":"iPad"}}]"#.utf8)
            .write(to: mobile.appendingPathComponent("mobile-devices-list_20261101T060000.json"))
        let summary = try SummaryJSONParser.decode(Data(
            #"{"date":"2026-11-01","totalDevices":3,"source":"jamf-cli","patchPct":50}"#.utf8))
        XCTAssertNil(TrendStore.resolvingMobile([summary], profile: profile).first?.mobile)
        XCTAssertNil(TrendStore.resolvingAgentCoverage([summary], profile: profile)
            .first?.securityAgentCoverage)
        let patched = TrendStore.resolvingPatch([summary], profile: profile).first
        XCTAssertEqual(patched?.patchPct, 50)
        XCTAssertEqual(patched?.patchPctBasis, summary.patchPctBasis)
    }

    /// `check` names the refusal through the one seam, never the raw path error.
    func testCheckWarnsAboutTheRefusedDataFolder() throws {
        _ = try workspace(dataDir: "/etc")
        let output = FileManager.default.temporaryDirectory
            .appendingPathComponent("check-\(UUID().uuidString).txt")
        FileManager.default.createFile(atPath: output.path, contents: nil)
        defer { try? FileManager.default.removeItem(at: output) }
        let handle = try FileHandle(forWritingTo: output)
        let saved = dup(2)
        fflush(stderr)
        dup2(handle.fileDescriptor, 2)
        _ = runCheck(profile: profile)
        fflush(stderr)
        dup2(saved, 2)
        close(saved)
        try handle.close()
        let text = try String(contentsOf: output, encoding: .utf8)
        XCTAssertTrue(text.contains("[warn] jamf_cli.data_dir is not used: "), text)
        XCTAssertFalse(text.contains("/etc"), "the typed value is not echoed")
    }
}
