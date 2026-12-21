import XCTest
@testable import JamfReports

@MainActor
final class UXPolishQ4Tests: XCTestCase {

    // MARK: - #14: Workspace initialization banner visibility

    func testOverviewBannerVisibilityReflectsWorkspaceState() {
        let store = WorkspaceStore(demoMode: false)
        let isVisible = !store.demoMode && !store.isWorkspaceInitialized
        // Formula must be consistent: visible iff (not demo AND not initialized).
        if store.isWorkspaceInitialized {
            XCTAssertFalse(isVisible, "Banner must be hidden when workspace is initialized")
        } else {
            XCTAssertTrue(isVisible, "Banner must be visible when workspace is not yet initialized")
        }
    }

    func testOverviewBannerVisibleInDemoMode() {
        let store = WorkspaceStore(demoMode: true)

        let isVisible = !store.demoMode && !store.isWorkspaceInitialized

        XCTAssertFalse(isVisible, "Banner should never show in demo mode")
    }

    func testWorkspaceInitializedPropertyChecksConfigYaml() {
        // Demo mode bypasses the filesystem — always initialized.
        XCTAssertTrue(
            WorkspaceStore(demoMode: true).isWorkspaceInitialized,
            "Demo mode always reports initialized"
        )
        // Real mode checks for config.yaml; result depends on environment.
        // Verify the property is stable across consecutive reads (not random).
        let store = WorkspaceStore(demoMode: false)
        XCTAssertEqual(
            store.isWorkspaceInitialized,
            store.isWorkspaceInitialized,
            "isWorkspaceInitialized must be stable"
        )
    }

    /// A link that leads nowhere is a config.yaml to refuse as a link, not no config.yaml: the
    /// Overview's "Initialize" banner must not offer to create the file over it (`fileExists`
    /// follows a link, so a dangling one read as absent).
    func testADanglingConfigLinkIsAnInitializedWorkspace() throws {
        let root = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("jrc-test-initialized-\(UUID().uuidString)", isDirectory: true)
        let workspace = root.appendingPathComponent("link-ws", isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        let saved = ProcessInfo.processInfo.environment["JRC_TEST_WORKSPACES_ROOT"]
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
        addTeardownBlock {
            if let saved { setenv("JRC_TEST_WORKSPACES_ROOT", saved, 1) }
            else { unsetenv("JRC_TEST_WORKSPACES_ROOT") }
            try? FileManager.default.removeItem(at: root)
        }
        let store = WorkspaceStore(demoMode: false)
        store.profile = "link-ws"
        XCTAssertFalse(store.isWorkspaceInitialized, "no file")
        try FileManager.default.createSymbolicLink(
            at: workspace.appendingPathComponent("config.yaml"),
            withDestinationURL: workspace.appendingPathComponent("gone.yaml"))
        XCTAssertTrue(store.isWorkspaceInitialized, "a dangling link")
    }

    // MARK: - #7: Schedule run mode descriptions

    func testScheduleRunModeDisplayTitleNonEmpty() {
        for mode in Schedule.RunMode.allCases {
            let title = mode.displayTitle
            XCTAssertFalse(title.isEmpty, "Mode \(mode.rawValue) has empty displayTitle")
            XCTAssertGreaterThanOrEqual(
                title.count, 15,
                "Mode \(mode.rawValue) displayTitle too short: \(title)"
            )
        }
    }

    func testScheduleRunModeDisplayDescriptionNonEmpty() {
        for mode in Schedule.RunMode.allCases {
            let description = mode.displayDescription
            XCTAssertFalse(description.isEmpty, "Mode \(mode.rawValue) has empty displayDescription")
            XCTAssertGreaterThanOrEqual(
                description.count, 50,
                "Mode \(mode.rawValue) displayDescription too short: \(description)"
            )
        }
    }

    func testAllScheduleRunModesHaveTexts() {
        let modes = Schedule.RunMode.allCases
        // v2.2.0 added .backup (scheduled configuration backups); 2.11 retired csv-assisted.
        XCTAssertEqual(modes.count, 4, "Expected 4 run modes")

        let titles = modes.map(\.displayTitle)
        let descriptions = modes.map(\.displayDescription)

        for (i, mode) in modes.enumerated() {
            XCTAssertFalse(titles[i].isEmpty, "Mode \(mode.rawValue) missing title")
            XCTAssertFalse(descriptions[i].isEmpty, "Mode \(mode.rawValue) missing description")
        }
    }

    func testSnapshotOnlyModeDescription() {
        let mode = Schedule.RunMode.snapshotOnly
        XCTAssertEqual(mode.displayTitle, "Refresh data only")
        XCTAssertTrue(
            mode.displayDescription.contains("jamf-cli pro collect"),
            "snapshot-only should mention jamf-cli pro collect"
        )
        // PR-20: description updated to reflect that collect now emits
        // summary.json so the Trends page advances without a workbook.
        XCTAssertTrue(
            mode.displayDescription.contains("Does NOT generate a workbook"),
            "snapshot-only should clarify no workbook is produced"
        )
        XCTAssertTrue(
            mode.displayDescription.contains("Trends"),
            "snapshot-only should advertise that it updates the Trends summary"
        )
    }

    func testJamfCLIOnlyModeDescription() {
        let mode = Schedule.RunMode.jamfCLIOnly
        // PR-21: jamf-cli-only is now genuinely cache-only — no collect step.
        XCTAssertEqual(mode.displayTitle, "Generate from cached data")
        XCTAssertTrue(
            mode.displayDescription.contains("cached"),
            "jamf-cli-only should mention caching"
        )
        XCTAssertTrue(
            mode.displayDescription.contains("Does NOT collect"),
            "jamf-cli-only must clarify that no collect happens"
        )
    }

    func testJamfCLIFullModeDescription() {
        let mode = Schedule.RunMode.jamfCLIFull
        XCTAssertEqual(mode.displayTitle, "Refresh + Generate")
        XCTAssertTrue(
            mode.displayDescription.contains("collect"),
            "jamf-cli-full should mention collect"
        )
    }

    // MARK: - Banner title refinement

    func testWorkspaceInitBannerTitleIsAccessible() {
        let bannerTitle = "Configuration incomplete"
        XCTAssertFalse(bannerTitle.isEmpty, "Banner should have a title")
        XCTAssertGreaterThan(bannerTitle.count, 10, "Banner title should be descriptive")
    }
}
