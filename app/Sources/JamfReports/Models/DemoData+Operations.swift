import Foundation

/// Demo data for the screens past the Overview, one section per screen. Every
/// value is written against the rest of `DemoData`: the 524-Mac fleet, the
/// Meridian devices in `deviceInventory`, the schedules in `scheduledRuns`, and
/// dates on or before `referenceDate`.
extension DemoData {

    /// A local date in April 2026, built like `referenceDate`.
    private static func demoDate(day: Int, hour: Int, minute: Int, second: Int = 0) -> Date {
        Calendar(identifier: .gregorian).date(
            from: DateComponents(
                year: 2026, month: 4, day: day, hour: hour, minute: minute, second: second)
        ) ?? referenceDate
    }

    // MARK: - Patch Compliance

    /// Zoom Workplace, which a demo Mac fails to patch; `patchTitleSummary`
    /// lists it last. Its counts put the fleet on the Patch trend's final 87.5%
    /// both ways it is measured: weighted by device (1,799 of 2,056) and as the
    /// mean of the four titles' rates, which is how a daily summary records it.
    static let zoomPatchTitle = PatchTitleSummary(
        title: "Zoom Workplace", latestVersion: "6.0.2",
        compliant: 378, total: 520, complianceLabel: "72.7%")

    /// Every title Patch Compliance tracks: the four the Devices screen lists.
    static var patchTitles: [PatchTitleSummary] { patchTitleSummary }

    /// A demo title's ID: its 1-based position in `patchTitles`.
    static func patchTitleID(_ title: String) -> String {
        guard let index = patchTitles.firstIndex(where: { $0.title == title }) else { return "" }
        return String(index + 1)
    }

    /// When each title's latest version shipped. Zoom's is past the 30 days
    /// Patch Compliance flags.
    private static let patchReleaseDates: [String: String] = [
        "Google Chrome": "2026-04-16T17:00:00Z",
        "Mozilla Firefox": "2026-04-14T15:00:00Z",
        "Jamf Self Service for macOS": "2026-04-07T16:00:00Z",
        "Zoom Workplace": "2026-03-18T18:00:00Z",
    ]

    /// Title ID → release date, the lookup `PatchReleaseDateService` builds.
    static let patchReleaseLookup: [String: String] = Dictionary(
        patchTitles.compactMap { title in
            patchReleaseDates[title.title].map { (patchTitleID(title.title), $0) }
        },
        uniquingKeysWith: { first, _ in first }
    )

    /// Version history for the Patch screen's card, built by the real calculator from daily
    /// rows: each title's previous version reached 95% before its latest shipped, and the
    /// latest climbs to today's compliance by `referenceDate`.
    static var patchVersionHistory: (versions: [VersionVelocity], dates: VersionDatesRead) {
        let calendar = Calendar(identifier: .gregorian)
        var days: [Date: [PatchStatusRow]] = [:]
        var versionRows: [PatchVersionDate] = []
        for title in patchTitles {
            let id = patchTitleID(title.title)
            guard let iso = patchReleaseDates[title.title],
                  let released = SOFAFeedService.parseSOFADate(iso),
                  let start = calendar.date(byAdding: .day, value: -21, to: released)
            else { continue }
            let previous = previousDemoVersion(title.latestVersion)
            let previousDate = calendar.date(byAdding: .day, value: -24, to: released) ?? released
            versionRows += [
                PatchVersionDate(titleId: id, title: title.title, version: title.latestVersion,
                                 releaseDate: iso, absoluteOrderId: "0"),
                PatchVersionDate(titleId: id, title: title.title, version: previous,
                                 releaseDate: ISO8601Time.string(previousDate),
                                 absoluteOrderId: "1"),
            ]
            var day = calendar.startOfDay(for: start)
            let span = max(referenceDate.timeIntervalSince(released), 1)
            while day <= referenceDate {
                let isLatest = day >= calendar.startOfDay(for: released)
                let share = isLatest
                    ? 0.1 + (Double(title.compliant) / Double(title.total) - 0.1)
                        * min(day.timeIntervalSince(released) / span, 1)
                    : min(0.6 + day.timeIntervalSince(start) / (21 * 86_400) * 0.35, 0.95)
                let onLatest = Int((share * Double(title.total)).rounded())
                days[day, default: []].append(PatchStatusRow(
                    title: title.title, id: id, onLatest: onLatest,
                    onOther: title.total - onLatest, total: title.total,
                    latest: isLatest ? title.latestVersion : previous, compliancePct: ""))
                day = calendar.date(byAdding: .day, value: 1, to: day)
                    ?? referenceDate.addingTimeInterval(1)
            }
        }
        let lookup = ReleaseDateLookup(versionRows: versionRows, releaseFilesNewestFirst: [])
        let rows = days.map { PatchVelocityBuilder.DayRows(date: $0.key, rows: $0.value) }
        let versions = PatchVelocityBuilder.versions(days: rows, lookup: lookup)
        return (versions, .rows(versionRows, stamp: "20260425T060100", bytes: Data()))
    }

    /// The demo's earlier version: the last numeric part one lower, else "<version> (earlier)".
    private static func previousDemoVersion(_ version: String) -> String {
        var parts = version.split(separator: ".").map(String.init)
        guard let last = parts.last, let number = Int(last), number > 0 else {
            return version + " (earlier)"
        }
        parts[parts.count - 1] = String(number - 1)
        return parts.joined(separator: ".")
    }

    /// One row per failing Mac and title, from the patch failures the Devices
    /// screen shows: seven failures on four Macs, Apr 21–25.
    static let patchFailures: [PatchFailureRow] = deviceInventory.flatMap { device in
        device.patchFailures.map { failure in
            PatchFailureRow(
                policy: failure.title,
                policyId: patchTitleID(failure.title),
                device: device.name,
                deviceId: device.id,
                statusDate: failure.date,
                attempt: patchAttempts(failure.status),
                lastAction: failure.status,
                serial: device.serial,
                osVersion: device.osVersion,
                username: device.user
            )
        }
    }

    /// Install attempts behind a status: a failed one has used all three.
    private static func patchAttempts(_ status: String) -> Int {
        switch status {
        case "Failed": return 3
        case "Retrying": return 2
        default: return 1
        }
    }

    static let patchStatus = PatchStatusService.Snapshot(
        titles: patchTitles.map { title in
            PatchStatusRow(
                title: title.title, id: patchTitleID(title.title),
                onLatest: title.compliant, onOther: title.total - title.compliant,
                total: title.total, latest: title.latestVersion,
                compliancePct: title.complianceLabel)
        },
        failures: patchFailures,
        sourceFile: nil,
        snapshotDate: referenceDate,
        failuresScanned: true
    )

    // MARK: - OS Updates

    /// The fleet against its macOS Sequoia 15.4 plans: the 385 Macs on a
    /// current release have completed and three are in error. Of 24 plans, the
    /// six failed or in exception and the one canceled are the failed-plans rows.
    static let updateStatus = UpdateStatusService.Snapshot(
        total: totalDevices,
        planTotal: 24,
        statusBreakdown: [
            .init(label: "INSTALLED", count: 385, colorHex: 0x30D158),
            .init(label: "DOWNLOADING", count: 92, colorHex: 0x007AFF),
            .init(label: "INSTALLING", count: 44, colorHex: 0x007AFF),
            .init(label: "ERROR", count: 3, colorHex: 0xFF453A),
        ],
        planStateBreakdown: [
            .init(label: "PlanCompleted", count: 12, colorHex: 0x30D158),
            .init(label: "CollectingOSUpdateStatus", count: 3, colorHex: 0x007AFF),
            .init(label: "PendingPlanValidation", count: 2, colorHex: 0xBF5AF2),
            .init(label: "PlanFailed", count: 3, colorHex: 0xFF453A),
            .init(label: "PlanException", count: 3, colorHex: 0xFF9F0A),
            .init(label: "PlanCanceled", count: 1, colorHex: 0x8E8E93),
        ],
        errorDevices: updateErrorDevices,
        failedPlans: updateFailedPlans,
        sourceFile: nil,
        snapshotDate: referenceDate,
        scanFailuresAvailable: true
    )

    private static let updateProductKey = "macOS Sequoia 15.4"

    /// The three Macs in ERROR. The first two are the Devices screen's Macs on
    /// macOS 14.7.4 and 13.7.6.
    private static let updateErrorDevices: [UpdateErrorDevice] = [
        updateErrorDevice("MERIDIAN-DK-MBA", "FVFYK2N5P8R3", "14.7.4", "d.kim",
                          updated: "2026-04-24T14:12:00Z"),
        updateErrorDevice("MERIDIAN-LV-MBA", "FVFXJ8L2R4M7", "13.7.6", "l.vasquez",
                          updated: "2026-04-23T16:40:00Z"),
        updateErrorDevice("MERIDIAN-GH-MBP", "C02WL8K3HV2D", "12.7.6", "g.hughes",
                          updated: "2026-04-22T09:05:00Z"),
    ]

    private static func updateErrorDevice(
        _ name: String, _ serial: String, _ os: String, _ user: String, updated: String
    ) -> UpdateErrorDevice {
        UpdateErrorDevice(
            name: name, serial: serial, deviceType: "Computer", osVersion: os,
            username: user, status: "ERROR", productKey: updateProductKey, updated: updated)
    }

    /// Every plan that did not finish: three failed, three in exception and one
    /// canceled, as the plan-state donut counts them.
    private static let updateFailedPlans: [UpdateFailedPlan] = [
        failedPlan("MERIDIAN-DK-MBA", "FVFYK2N5P8R3", "14.7.4", "d.kim",
                   "PlanFailed", "Install", "Insufficient disk space",
                   "2026-04-24T14:12:00Z"),
        failedPlan("MERIDIAN-LV-MBA", "FVFXJ8L2R4M7", "13.7.6", "l.vasquez",
                   "PlanException", "Download", "Network timeout after 3 retries",
                   "2026-04-23T16:40:00Z"),
        failedPlan("MERIDIAN-GH-MBP", "C02WL8K3HV2D", "12.7.6", "g.hughes",
                   "PlanFailed", "Validate", "Signature verification failed",
                   "2026-04-22T09:05:00Z"),
        failedPlan("MERIDIAN-NP-MBA", "FVFZM2L7Q9K4", "14.7.4", "n.patel",
                   "PlanException", "Install", "Power management conflict",
                   "2026-04-25T01:15:00Z"),
        failedPlan("MERIDIAN-EM-MBP", "C02XN4R8JG2T", "13.7.6", "e.moreau",
                   "PlanFailed", "Restart", "Failed to apply updates on restart",
                   "2026-04-21T20:30:00Z"),
        failedPlan("MERIDIAN-KO-MM", "FVFYL9P3N7J2", "14.7.4", "k.okafor",
                   "PlanException", "Download", "Storage full during download",
                   "2026-04-22T11:20:00Z"),
        failedPlan("MERIDIAN-SN-MBA", "FVFXM6K2P4H8", "14.7.4", "s.nguyen",
                   "PlanCanceled", "Install", "User canceled installation",
                   "2026-04-21T15:10:00Z"),
    ]

    private static func failedPlan(
        _ name: String, _ serial: String, _ os: String, _ user: String,
        _ state: String, _ action: String, _ error: String, _ lastEvent: String
    ) -> UpdateFailedPlan {
        UpdateFailedPlan(
            name: name, serial: serial, deviceType: "Computer", osVersion: os,
            username: user, state: state, action: action, version: "15.4",
            error: error, lastEvent: lastEvent)
    }

    // MARK: - Policy & Profile Health

    /// jamf-cli's policy checks carry two severities: `no_scope` is a warning
    /// and `no_category` is info. The table holds the 8 and 4 the tiles count.
    static let policyHealth = PolicyHealthService.Snapshot(
        summary: PolicyStatusSummary(
            totalPolicies: 47, enabled: 38, disabled: 9,
            configFindings: 12, warnings: 8, info: 4),
        findings: [
            noScopeFinding("12", "Microsoft Office 2019 - Install (Legacy)"),
            noScopeFinding("18", "Rosetta 2 - Install"),
            noScopeFinding("23", "Printer - Meridian East 3rd Floor"),
            noScopeFinding("31", "macOS Monterey - Upgrade"),
            noScopeFinding("36", "Test - Dock Reset"),
            noScopeFinding("40", "Cisco AnyConnect - Remove"),
            noScopeFinding("44", "Clinical Kiosk - Setup"),
            noScopeFinding("52", "Zoom Workplace - Update (Pilot)"),
            noCategoryFinding("7", "Rename Computer"),
            noCategoryFinding("9", "Set Time Server"),
            noCategoryFinding("15", "Enable Remote Management"),
            noCategoryFinding("58", "Collect Diagnostics"),
        ],
        profiles: [
            profileFailure("0-104", "Certificate Authority", "Computer", 15, 11,
                           "2026-04-24", "The certificate payload could not be installed"),
            profileFailure("1-109", "Chrome Enterprise", "Computer", 7, 6,
                           "2026-04-21", "Profile installation timed out"),
            profileFailure("2-107", "Dock Preferences", "Computer", 8, 5,
                           "2026-04-23", "Payload rejected by managed client"),
            profileFailure("3-102", "Exchange Email Setup", "Computer", 3, 3,
                           "2026-04-15", "Account already exists on device"),
            profileFailure("4-111", "Time Zone Settings", "Mobile Device", 1, 1,
                           "2026-04-08", "Device offline during push"),
        ],
        profileSummary: ProfileFailureSummary(
            totalErrors: 34, uniqueProfiles: 5, uniqueDevices: 22, days: 30),
        sourceFile: nil,
        snapshotDate: referenceDate
    )

    private static func noScopeFinding(_ id: String, _ policy: String) -> PolicyFinding {
        PolicyFinding(severity: "warning", policy: policy, policyId: id,
                      check: "no_scope", detail: "No targets in scope")
    }

    private static func noCategoryFinding(_ id: String, _ policy: String) -> PolicyFinding {
        PolicyFinding(severity: "info", policy: policy, policyId: id,
                      check: "no_category", detail: "Uncategorised")
    }

    private static func profileFailure(
        _ id: String, _ name: String, _ deviceType: String, _ errors: Int, _ devices: Int,
        _ lastError: String, _ topError: String
    ) -> PolicyHealthService.ProfileFailure {
        PolicyHealthService.ProfileFailure(
            id: id, name: name, deviceType: deviceType, errors: errors, devices: devices,
            lastError: lastError, topError: topError)
    }

    // MARK: - Groups & Searches

    /// 18 computer groups (11 smart, 7 static), 4 mobile device groups and 2
    /// advanced mobile searches, named for the demo fleet. Member counts follow the
    /// fleet facts, and the four groups the Health Audit's analysis calls unused are
    /// `unusedGroups`.
    static let groupInventory: GroupInventoryService.Snapshot = {
        let computerSpecs = computerGroupSpecs
        let mobileSpecs = mobileGroupSpecs
        let unusedIDs = Set(unusedGroups.map(\.id))
        return GroupInventoryService.Snapshot(
            advancedMobileSearches: demoMobileSearches,
            classicComputerGroups: computerSpecs.map {
                ClassicGroupRow(demoID: $0.id, name: $0.name, isSmart: $0.smart)
            },
            classicMobileGroups: mobileSpecs.map {
                ClassicGroupRow(demoID: $0.id, name: $0.name, isSmart: $0.smart)
            },
            decodedAnySource: true,
            sourceFile: nil,
            snapshotDate: referenceDate,
            computerDetails: Dictionary(uniqueKeysWithValues: computerSpecs.map {
                ($0.id, GroupInventoryService.GroupDetail(
                    memberCount: $0.members, description: $0.description,
                    unused: unusedIDs.contains(String($0.id))))
            }),
            mobileDetails: Dictionary(uniqueKeysWithValues: mobileSpecs.map {
                ($0.id, GroupInventoryService.GroupDetail(
                    memberCount: $0.members, description: $0.description, unused: nil))
            }),
            analysisDate: groupAnalysisRunDate,
            unscopedPolicyCount: policyHealth.findings.filter { $0.check == "no_scope" }.count
        )
    }()

    private struct GroupSpec {
        let id: Int
        let name: String
        let smart: Bool
        let members: Int
        let description: String?
    }

    private static var computerGroupSpecs: [GroupSpec] {
        let stale = totalDevices - Int((activeDevicesTrend.last ?? 0).rounded())
        let unfileVaulted = securityControls.total - securityControls.fileVault
        let unused = Dictionary(uniqueKeysWithValues: unusedGroups.map { ($0.id, $0) })
        func unusedSpec(_ id: Int, _ description: String) -> GroupSpec {
            let group = unused[String(id)]
            return GroupSpec(
                id: id, name: group?.name ?? "", smart: group?.type == "smart",
                // Every demo unused group carries a count (`DemoDataSecurityTests` unwraps them).
                members: group?.memberCount ?? 0, description: description)
        }
        return [
            GroupSpec(id: 1, name: "All Managed Macs", smart: true,
                      members: totalDevices, description: "Every enrolled, managed Mac"),
            GroupSpec(id: 2, name: "macOS Below 15.3.2", smart: true,
                      members: 41, description: "Scope for the update nudge policy"),
            GroupSpec(id: 4, name: "FileVault Not Enabled", smart: true,
                      members: unfileVaulted, description: nil),
            GroupSpec(id: 5, name: "Stale - No Check-in 30 Days", smart: true,
                      members: stale, description: "Feeds Offline Outreach"),
            GroupSpec(id: 7, name: "CrowdStrike Falcon Not Running", smart: true,
                      members: 9, description: nil),
            GroupSpec(id: 9, name: "\(complianceBaseline) - Failing Rules", smart: true,
                      members: 62, description: "Macs failing one or more baseline rules"),
            GroupSpec(id: 11, name: "Google Chrome Not on Latest", smart: true,
                      members: 57, description: nil),
            GroupSpec(id: 14, name: "Clinical Department Macs", smart: true,
                      members: 138, description: "Department equals Clinical"),
            GroupSpec(id: 16, name: "Apple Silicon Macs", smart: true,
                      members: 447, description: nil),
            GroupSpec(id: 18, name: "Pilot - macOS Updates", smart: false,
                      members: 24, description: "Early ring for OS updates"),
            GroupSpec(id: 21, name: "Executive Leadership", smart: false,
                      members: 11, description: nil),
            GroupSpec(id: 23, name: "Loaner Pool", smart: false,
                      members: 14, description: "Spare Macs at the help desk"),
            GroupSpec(id: 26, name: "Lab Macs - Meridian East", smart: false,
                      members: 32, description: nil),
            GroupSpec(id: 29, name: "Exclusions - Patch Deferral", smart: false,
                      members: 6, description: "Excluded from automatic patching"),
            unusedSpec(118, "Superseded by the Pilot - macOS Updates group"),
            unusedSpec(164, "Beta cohort from last spring"),
            unusedSpec(207, "Kiosks retired in the Q1 refresh"),
            unusedSpec(231, "Used for the Chrome 118 rollout"),
        ]
    }

    private static var mobileGroupSpecs: [GroupSpec] {
        [
            GroupSpec(id: 3, name: "All Managed iPads", smart: true,
                      members: 19, description: "Every managed iPad"),
            GroupSpec(id: 6, name: "Clinical iPads", smart: true,
                      members: 11, description: nil),
            GroupSpec(id: 8, name: "iOS Below 18.2", smart: true,
                      members: 3, description: nil),
            GroupSpec(id: 12, name: "Loaner iPhones", smart: false,
                      members: 0, description: "Filled when phones are issued"),
        ]
    }

    private static let demoMobileSearches = [
        AdvancedMobileSearchRow(
            id: "3", name: "iPads Not Inventoried in 7 Days",
            criteria: [
                searchCriterion("Last Inventory Update", 0, "more than x days ago", "7"),
                searchCriterion("Model", 1, "like", "iPad"),
            ],
            displayFields: ["Display Name", "Serial Number", "Username",
                            "Last Inventory Update"],
            siteId: "-1"),
        AdvancedMobileSearchRow(
            id: "5", name: "User-Enrolled Devices",
            criteria: [searchCriterion("Device Ownership Type", 0, "is", "User Enrollment")],
            displayFields: ["Display Name", "Username", "OS Version"],
            siteId: "-1"),
    ]

    private static func searchCriterion(
        _ name: String, _ priority: Int, _ searchType: String, _ value: String
    ) -> AdvancedMobileSearchCriterion {
        AdvancedMobileSearchCriterion(
            name: name, priority: priority, andOr: "and", searchType: searchType,
            value: value, openingParen: false, closingParen: false)
    }

    // MARK: - Generated Reports

    /// One file in the demo's Generated Reports folder.
    private struct ReportFile: Sendable {
        let name: String
        let bytes: Int64
        let date: String
        let source: String
        let sheets: Int
        let devices: Int?
        /// The file's time as `date` reads it, for the Generated column's sort.
        let modified: Date?
    }

    private static let weeklyExecutive = "Weekly Executive Report"
    private static let mobileInventory = "Mobile Inventory (iPad)"

    /// Newest first, as `ReportLibrary.list` sorts them: the weekday Mobile
    /// Inventory (iPad) run's week and the last two Weekly Executive Reports,
    /// each with its HTML and CSV folder, named for their schedules in `scheduledRuns`.
    /// Workbooks carry that day's Mac count, as a summary would give them.
    private static let reportFiles: [ReportFile] = [
        reportFile("2026-04-24_073305", "xlsx", 702_464, "Apr 24, 07:33", mobileInventory),
        reportFile("2026-04-23_073248", "xlsx", 701_952, "Apr 23, 07:32", mobileInventory),
        reportFile("2026-04-22_073251", "xlsx", 700_416, "Apr 22, 07:32", mobileInventory),
        reportFile("2026-04-21_073244", "xlsx", 699_904, "Apr 21, 07:32", mobileInventory),
        reportFile("2026-04-20_073302", "xlsx", 699_392, "Apr 20, 07:33", mobileInventory),
        reportFile("2026-04-20_070231", "html", 2_412_877, "Apr 20, 07:02", weeklyExecutive),
        reportFile("2026-04-20_070214", "xlsx", 1_284_506, "Apr 20, 07:02", weeklyExecutive),
        reportFile("2026-04-20_070214", ReportEngine.csvFolderSuffix, 3_906_118,
                   "Apr 20, 07:02", weeklyExecutive),
        reportFile("2026-04-13_070227", "html", 2_398_104, "Apr 13, 07:02", weeklyExecutive,
                   weeksAgo: 1),
        reportFile("2026-04-13_070209", "xlsx", 1_279_318, "Apr 13, 07:02", weeklyExecutive,
                   weeksAgo: 1),
        reportFile("2026-04-13_070209", ReportEngine.csvFolderSuffix, 3_881_402,
                   "Apr 13, 07:02", weeklyExecutive, weeksAgo: 1),
    ]

    /// A report named the way `ReportEngine.resolveOutputURL` names one. The
    /// Executive template writes 9 sheets and the Asset template 10.
    private static func reportFile(
        _ stamp: String, _ ext: String, _ bytes: Int64, _ date: String, _ source: String,
        weeksAgo: Int = 0
    ) -> ReportFile {
        let isWorkbook = ext == "xlsx"
        let sheets = source == weeklyExecutive ? 9 : 10
        let lastWeek = totalDevicesTrend.count - 1 - weeksAgo
        let macs = Int((totalDevicesTrend[safe: lastWeek] ?? Double(totalDevices)).rounded())
        // A CSV folder is the workbook's name with `_csv` (`ReportEngine.csvFolderURL`).
        let name = ext == ReportEngine.csvFolderSuffix
            ? "jamf_report_\(org.profile)_\(stamp)\(ext)"
            : "jamf_report_\(org.profile)_\(stamp).\(ext)"
        return ReportFile(
            name: name, bytes: bytes, date: date,
            source: source, sheets: isWorkbook ? sheets : 0, devices: isWorkbook ? macs : nil,
            modified: stampDate(stamp))
    }

    /// The time a stamp such as `2026-04-24_073305` names, seconds included so two files of one
    /// minute sort in the order they were written, in April 2026 like every demo date; nil for
    /// any other shape, so a date is never made up.
    private static func stampDate(_ stamp: String) -> Date? {
        let parts = stamp.split(separator: "_")
        guard parts.count == 2, parts[0].hasPrefix("2026-04-"), parts[1].count == 6,
              let day = Int(parts[0].suffix(2)), let hour = Int(parts[1].prefix(2)),
              let minute = Int(parts[1].dropFirst(2).prefix(2)),
              let second = Int(parts[1].suffix(2)) else { return nil }
        return demoDate(day: day, hour: hour, minute: minute, second: second)
    }

    /// The demo's Generated Reports list. The sidebar's badge counts it.
    static let generatedReports: [Report] = reportFiles.map { file in
        Report(name: file.name, size: FileDisplay.size(file.bytes),
               date: file.modified.map(FileDisplay.shortDate) ?? file.date,
               source: ReportLibrary.sourceLabel(forFilename: file.name, schedule: file.source),
               sheets: file.sheets, devices: file.devices, bytes: file.bytes,
               modified: file.modified)
    }

    /// Totals for the Generated Reports tiles. The files come from seven runs,
    /// fewer than `output.keep_latest_runs` keeps, so none have been archived.
    static let generatedReportStats = ReportLibrary.Stats(
        count: reportFiles.count,
        totalBytes: reportFiles.reduce(Int64(0)) { $0 + $1.bytes },
        archivedCount: 0
    )

    // MARK: - Backups

    /// Newest first, as `BackupLibrary.list` sorts them: April's four Saturday
    /// scheduled backups, and one taken by hand before the macOS 15.4 rollout.
    static let backups: [BackupRecord] = [
        scheduledBackup(day: 25, fileCount: 1_291, bytes: 4_437_016),
        scheduledBackup(day: 18, fileCount: 1_288, bytes: 4_421_540),
        backup(label: "pre-15.4-rollout", created: demoDate(day: 14, hour: 16, minute: 42),
               fileCount: 1_286, bytes: 4_409_872),
        scheduledBackup(day: 11, fileCount: 1_284, bytes: 4_398_230),
        scheduledBackup(day: 4, fileCount: 1_279, bytes: 4_371_902),
    ]

    /// Labelled like a scheduled run labels its backup.
    private static func scheduledBackup(day: Int, fileCount: Int, bytes: Int64) -> BackupRecord {
        let created = demoDate(day: day, hour: 5, minute: 30)
        return backup(
            label: "scheduled-\(BackupMaintenance.dateStamp(now: created))",
            created: created, fileCount: fileCount, bytes: bytes)
    }

    /// Named the way `CLIBridge.backup` names the folder: the UTC timestamp.
    private static func backup(
        label: String, created: Date, fileCount: Int, bytes: Int64
    ) -> BackupRecord {
        let name = String(ISO8601Time.string(created)
            .replacingOccurrences(of: ":", with: "")
            .replacingOccurrences(of: "-", with: "")
            .prefix(15))
        return BackupRecord(
            name: name, label: label, created: created, sizeBytes: bytes,
            fileCount: fileCount, url: demoBackupURL(name))
    }

    /// Demo backups are not on disk. Their URLs sit inside /dev/null, a file, so
    /// no folder can exist there: the Backups screen disables and guards every
    /// action on a demo backup, and a missed guard fails instead of touching a
    /// real workspace.
    private static func demoBackupURL(_ name: String) -> URL {
        URL(fileURLWithPath: "/dev/null", isDirectory: false)
            .appendingPathComponent(name, isDirectory: true)
    }
}

private extension ClassicGroupRow {
    /// The decoder's `init(from:)` replaces the memberwise initializer, so demo
    /// rows get their own.
    init(demoID: Int, name: String, isSmart: Bool) {
        self.id = demoID
        self.isSmart = isSmart
        self.name = name
    }
}
