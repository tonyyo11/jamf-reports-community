// Per-file counts of the review-checklist greps that `ChecklistClassScanTests` holds. A count may
// fall; it may not rise, and a file missing here may not appear. The counts are a snapshot taken
// 2026-12-17, so a site listed here has not been audited, save where the list says so; remove an
// entry when its last site goes.
enum ChecklistScanBaselines {
    /// Class 13, under Engine: removals of a whole entry, each read when the scan was added
    /// (2026-12-24). None takes a folder another Mac can write to.
    static let wholeFolderRemovals: [String: Int] = [
        // a copy of one file; `discard`, for this run's own staging entries
        "Engine/AtomicInstall.swift": 2,
        // the staged workbook file
        "Engine/OOXMLWriter.swift": 1,
        // the print file
        "Engine/PDFExporter.swift": 1,
        // this run's staging folder
        "Engine/ReportEngine+CSVFolder.swift": 1,
        // the staged page, twice
        "Engine/ReportEngine+Dashboard.swift": 2,
        // this run's staging folder in the archive, and its staged copy of one file there
        // (`replaceArchived`: a random name this call made, a link removed as a link); the print
        // file
        "Engine/ReportEngine.swift": 3,
        // the staged manifest file
        "Engine/RunManifest.swift": 1,
    ]

    /// Class 5, under Sources/JamfReports: raw reads that skip `BoundedFile`.
    static let rawFileReads: [String: Int] = [
        "App/AcknowledgementsView.swift": 1,
        "App/HeadlessRun.swift": 1,
        "Engine/CoreDashboard.swift": 1,
        "Engine/HtmlReport+Sections.swift": 1,
        "Engine/PDFExporter.swift": 1,
        "Engine/ReportEngine+Dashboard.swift": 1,
        "Engine/ReportEngine.swift": 2,
        "Engine/SnapshotManifest.swift": 4,
        "Services/AttentionLog.swift": 1,
        "Services/BackupMaintenance.swift": 4,
        "Services/CLIBridge.swift": 2,
        // Folder listings, each after an entry() check refuses a link or a non-folder.
        "Services/ChangeLogFacts.swift": 1,
        "Services/ChangeLogStore.swift": 2,
        "Services/CloudStorage.swift": 1,
        "Services/ConfigDoctorService+Environment.swift": 1,
        "Services/ConfigDoctorService.swift": 2,
        "Services/ConfigService.swift": 1,
        "Services/DeviceInventoryService.swift": 1,
        "Services/DiagnosticBundleService.swift": 3,
        "Services/FileSystemHelpers.swift": 3,
        "Services/FleetDeviceStore.swift": 1,
        "Services/JamfCLIInstaller.swift": 2,
        "Services/LaunchAgentService.swift": 2,
        "Services/LogRedactor.swift": 1,
        "Services/ProfileService.swift": 2,
        "Services/ProtectBackup.swift": 1,
        // Lists /Users for the old-name link: folder names only, no file is read.
        "Services/RenameUpgrade.swift": 1,
        "Services/ReportLibrary.swift": 2,
        "Services/RunHistoryService.swift": 1,
        "Services/ScheduleStore.swift": 1,
        "Services/ScheduledRunRecorder.swift": 1,
        "Services/ScheduledRunSignals.swift": 1,
        "Services/SharedConfigPin.swift": 2,
        "Services/SharedWorkspace.swift": 1,
        "Services/SnapshotArchiveService.swift": 1,
        "Services/SnapshotRetentionService.swift": 1,
        "Services/StateFileStore.swift": 1,
        "Services/SummaryJSONParser.swift": 2,
        "Services/TickRunner.swift": 1,
        "Services/TickScheduler.swift": 2,
        "Services/TrendStore.swift": 2,
        "Services/WorkspaceMergeExecutor.swift": 1,
        "Services/WorkspaceMergePlan.swift": 1,
        "Services/WorkspaceMigration.swift": 1,
        "Services/WorkspaceStore+Refresh.swift": 2,
        "Services/WorkspaceStore.swift": 1,
        "Views/AutomationView.swift": 1,
        "Views/BackupsView.swift": 1,
        "Views/SourcesView.swift": 2,
    ]

    /// Class 20, under Views/: `.font(.system(size:`.
    static let literalFonts: [String: Int] = [
        "Views/AddSheet.swift": 1,
        "Views/AuditView.swift": 2,
        "Views/BackupsView.swift": 3,
        "Views/CSVEAWalkthroughSheet.swift": 1,
        "Views/ComplianceBenchmarksView.swift": 2,
        "Views/CompliancePostureView.swift": 11,
        "Views/ConfigView.swift": 3,
        "Views/ConnectionCard.swift": 2,
        "Views/CustomizeGuideSheet.swift": 3,
        "Views/CustomizeView.swift": 2,
        "Views/DashboardChartExport.swift": 3,
        "Views/DeviceRow.swift": 1,
        "Views/EnvironmentCard.swift": 1,
        "Views/ExtensionAttributesView.swift": 8,
        "Views/FirstLaunchChooserView.swift": 1,
        "Views/GettingStartedCard.swift": 1,
        "Views/OnboardingPrivilegesBox.swift": 1,
        "Views/OnboardingView.swift": 10,
        "Views/OverviewCustomizeSheet.swift": 4,
        "Views/OverviewView+Cards.swift": 1,
        "Views/OverviewView+Layout.swift": 2,
        "Views/PatchView.swift": 15,
        "Views/ProductConnectSheetView.swift": 2,
        "Views/ProtectView.swift": 1,
        "Views/ReauthenticateSheet.swift": 4,
        "Views/ReportsView.swift": 3,
        "Views/RunsView.swift": 1,
        "Views/SchedulesView.swift": 7,
        "Views/SecurityPostureView.swift": 3,
        "Views/SettingsView.swift": 2,
        "Views/Sidebar.swift": 2,
        "Views/SourcesView.swift": 6,
        "Views/TrendsHeroChart.swift": 5,
        "Views/TrendsSupport.swift": 4,
        "Views/TrendsView+Comparison.swift": 3,
        "Views/UnassignedProfilesCard.swift": 1,
        "Views/UpdatesView.swift": 5,
    ]

    /// Class 20, under Views/: `Color(hex:` and a literal `cornerRadius:`.
    static let literalColorsAndRadii: [String: Int] = [
        "Views/AddSheet.swift": 5,
        "Views/AuditView.swift": 4,
        "Views/BackupsView.swift": 3,
        "Views/CLIStatusChip.swift": 2,
        "Views/CSVEAWalkthroughSheet.swift": 2,
        "Views/ComplianceBenchmarksView.swift": 8,
        "Views/CompliancePostureView.swift": 22,
        "Views/ConfigView.swift": 6,
        "Views/CustomizeView.swift": 4,
        "Views/DDMBlueprintView.swift": 2,
        "Views/DashboardChartExport.swift": 4,
        "Views/DevicePlatformBar.swift": 1,
        "Views/ExistingCLISetupView.swift": 1,
        "Views/ExtensionAttributesView.swift": 5,
        "Views/FirstLaunchChooserView.swift": 1,
        "Views/FleetView+Mobile.swift": 1,
        "Views/GenerateSheet.swift": 2,
        "Views/LogViewerView.swift": 1,
        "Views/MobileOverviewCard.swift": 3,
        "Views/OnboardingPrivilegesBox.swift": 2,
        "Views/OnboardingView.swift": 3,
        "Views/OutreachView.swift": 2,
        "Views/OverviewSupport.swift": 2,
        "Views/OverviewView+Banners.swift": 2,
        "Views/OverviewView+Cards.swift": 5,
        "Views/OverviewView+Detail.swift": 2,
        "Views/OverviewView+Sections.swift": 2,
        "Views/PatchView.swift": 1,
        "Views/PlatformOverviewSection.swift": 1,
        "Views/ProtectView.swift": 6,
        "Views/ReportsView.swift": 1,
        "Views/RunsView.swift": 2,
        "Views/SecurityPostureView.swift": 9,
        "Views/Sidebar.swift": 6,
        "Views/SourcesView.swift": 1,
        "Views/TrendsHeroChart.swift": 5,
        "Views/TrendsSupport.swift": 14,
        "Views/TrendsView+Comparison.swift": 1,
        "Views/TrendsView+Header.swift": 5,
        "Views/UpdatesView.swift": 15,
    ]

    /// A Mac left out of a per-row screen by the record's own managed text. The screens ask the
    /// keys (`FleetScope.partition(_:keys:)`, `keeps(_:keys:)`); what stays is the definition and
    /// its no-keys fallback (`FleetScope`), the drift reader's own-flag rows, the enrolled
    /// population of Management health and the enrollment finding, and the Managed reading.
    static let ownFlagMembership: [String: Int] = [
        "Engine/SnapshotFleetDrift.swift": 1,
        "Models/EnrollmentSafetyNet.swift": 1,
        "Models/FleetScope.swift": 4,
        "Models/ManagementHealth.swift": 1,
        "Services/FleetDeviceConverters.swift": 1,
    ]

    /// The Managed-off reading in a query or count: the Unmanaged list and the on/off rows, which
    /// are facts about the flag, never membership (`FleetScope.keptPredicate` is).
    static let managedOffReadings: [String: Int] = [
        "Models/FleetCounts.swift": 2,
        "Models/FleetScope.swift": 1,
        "Services/SecurityCoverage.swift": 3,
        "Views/OverviewView+Detail.swift": 1,
    ]

    /// Matches that escape no value: a quoted name read back (`ProfileService`).
    static let escapesWithoutLiteral: [String: Int] = [
        "Services/ProfileService.swift": 1,
    ]
}
