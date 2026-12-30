// Per-file counts of the snapshot-read entry points that `SnapshotReadSeamScanTests` holds. A
// count may fall; it may not rise, and a file missing here may not appear. The counts are a
// snapshot taken at the last rebase onto development (2026-12-22), so a site listed here has not
// moved onto `SnapshotKindRow` yet; remove an entry when its last site goes.
enum SnapshotReadScanBaselines {
    static let entryPoints: [String: Int] = [
        "Engine/CoreDashboard.swift": 3,
        "Engine/DeviceScanPasses.swift": 5,
        "Engine/EASheets.swift": 1,
        "Engine/HtmlReport+FleetScope.swift": 3,
        // A source is dated by the file its loader read; those picks read nothing.
        "Engine/HtmlReport+Inputs.swift": 13,
        "Engine/HtmlReport+Sections.swift": 1,
        "Engine/HtmlReport.swift": 4,
        "Engine/JamfCLIDecoder.swift": 5,
        "Engine/PatchVelocityBuilder.swift": 1,
        "Engine/ReportEngine+ADEDevices.swift": 2,
        "Engine/ReportEngine+EnvironmentFinalize.swift": 1,
        "Engine/ReportEngine+FleetScope.swift": 2,
        "Engine/ReportEngine+FleetSides.swift": 2,
        "Engine/ReportEngine+ManagementSummary.swift": 2,
        "Engine/ReportEngine+SiteScope.swift": 2,
        "Engine/ReportEngine.swift": 7,
        "Engine/SchoolDashboard.swift": 1,
        "Engine/ServerHealthReduction.swift": 1,
        "Engine/SnapshotManifest.swift": 1,
        "Models/DeploymentHealth.swift": 4,
        // Records what it could not open; parses its own shape, not a row.
        "Models/EnrollmentToken.swift": 2,
        "Models/HardwareEncryption.swift": 1,
        "Models/MacSectionFacts.swift": 2,
        "Models/ManagementHealth.swift": 2,
        "Models/MobileFinding.swift": 1,
        "Models/MobileSummary.swift": 1,
        "Models/ProtectSetAttachment.swift": 2,
        "Models/SecurityCloudSummaryFigures.swift": 1,
        "Models/ServerHealth.swift": 2,
        "Services/BoundedFile.swift": 2,
        "Services/CollectedEACandidates.swift": 2,
        "Services/ComplianceBenchmarksService.swift": 5,
        "Services/CompliancePostureService.swift": 3,
        "Services/ConfigDoctorService.swift": 2,
        "Services/DDMBlueprintService.swift": 4,
        "Services/DDMDeviceStatusService.swift": 5,
        "Services/DuplicateSerialService.swift": 2,
        "Services/EAParseHealthService.swift": 1,
        "Services/ExtensionAttributeService.swift": 5,
        // holdsSnapshot picks to say a file is there; reads nothing.
        "Services/FileSystemHelpers.swift": 5,
        "Services/FleetDeviceStore.swift": 2,
        "Services/GroupInventoryService.swift": 6,
        "Services/MDMCommandHealthService.swift": 2,
        "Services/MSCPComplianceService.swift": 1,
        // The inventory read records what it could not open; it parses its own shape.
        "Services/MobileFleetService.swift": 9,
        "Services/OverviewLiveData.swift": 1,
        "Services/PatchReleaseDateService+Versions.swift": 2,
        "Services/PatchReleaseDateService.swift": 1,
        "Services/PatchStatusService.swift": 5,
        "Services/PolicyHealthService.swift": 6,
        "Services/PresentController.swift": 1,
        "Services/ProtectAgentHealthLoader.swift": 5,
        "Services/ProtectDashboardService.swift": 1,
        "Services/RiskScoringService.swift": 1,
        // The pick and the bounded read, which records what it could not open. The reader takes
        // untyped rows, bare or in an envelope, which SnapshotKindRow's typed decode does not.
        "Services/SchoolFleetService.swift": 2,
        "Services/SecurityPostureService.swift": 3,
        "Services/SecurityScoreInputs.swift": 3,
        "Services/SnapshotKindRow.swift": 2,
        "Services/TrendStore.swift": 1,
        "Services/UpdateStatusService.swift": 5,
        "Views/AuditView.swift": 1,
    ]

    /// The reads answered as empty that `SnapshotReadSeamScanTests` counts in `Services/` and
    /// `Views/`. Each was read on 2026-12-24; the word says why an empty answer there is safe,
    /// in line order where a file has several. `open` marks one where it is not.
    static let emptyReads: [String: Int] = [
        "Services/AttentionLog.swift": 1,  // open
        "Services/ConfigDoctorService+Values.swift": 1,  // reported
        "Services/ConfigDoctorService.swift": 2,  // open, open
        "Services/FileSystemHelpers.swift": 1,  // paired
        "Services/LaunchAgentService.swift": 2,  // dedupe, open
        "Services/LegacyResidueLog.swift": 1,  // repeats
        "Services/PatchReleaseDateService.swift": 1,  // unknown
        "Services/ProfileService.swift": 1,  // unread
        "Services/RunHistoryService.swift": 1,  // refuses
        "Services/SOFAScoreFeed.swift": 1,  // open
        "Services/ScheduleStore.swift": 1,  // definition
        "Services/ScheduledRunSignals.swift": 1,  // retries
        "Services/SnapshotRetentionService.swift": 1,  // open
        "Services/StateFileStore.swift": 1,  // open
        "Services/TickRunner.swift": 1,  // open
        // fallback, redo, fallback, open, redo, next-fire, redo, open, open
        // The two added are tick state, where an unreadable field must not cost the others.
        "Services/TickScheduler.swift": 9,
        "Services/TrendStore+StaleRecount.swift": 1,  // cache
        "Services/WorkspaceStore.swift": 1,  // open
        "Views/AutomationView.swift": 2,  // open, open
        "Views/ConfigView.swift": 1,  // reported
        "Views/UpdatesView.swift": 1,  // open
    ]
}
