import Foundation

/// Fictional org "Meridian Health" — ported verbatim from `data.jsx` in the design
/// handoff. Used by SwiftUI previews and the in-app Demo Mode toggle. No real
/// customer data ever reaches this file.
enum DemoData {

    static let org = Org(
        name: "Meridian Health",
        short: "MERIDIAN",
        jamfURL: "https://meridian.jamfcloud.example",
        profile: "meridian-prod",
        apiClient: "reporting-svc"
    )

    /// The demo dataset's "now": the Daily Snapshot Collection run on Apr 25, 2026
    /// that every dated demo value is written against. Demo screens measure ages
    /// ("3 days ago", days behind) from here rather than the real clock, so the
    /// fixed dataset never reads as months out of date.
    static let referenceDate: Date = Calendar(identifier: .gregorian).date(
        from: DateComponents(year: 2026, month: 4, day: 25, hour: 6, minute: 1)
    ) ?? Date(timeIntervalSince1970: 1_777_096_860)

    // 26 weekly snapshots, ending on `referenceDate`'s day, so the Overview's "Issues as of"
    // day is the snapshot day. They ended on Apr 20, five days before the Apr 25 snapshot.
    static let trendDates: [String] = {
        var dates: [String] = []
        let cal = Calendar(identifier: .iso8601)
        var end = cal.startOfDay(for: referenceDate)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        for i in stride(from: 25, through: 0, by: -1) {
            let d = cal.date(byAdding: .day, value: -i * 7, to: end)!
            dates.append(formatter.string(from: d))
        }
        return dates
    }()

    /// Reproducible synthetic trend (deterministic — no `Math.random()` jitter so
    /// SwiftUI previews are stable across launches).
    static func trend(start: Double, end: Double, jitter: Double = 6, n: Int = 26) -> [Double] {
        (0..<n).map { i in
            let t = Double(i) / Double(n - 1)
            let v = start + (end - start) * t + sin(Double(i) * 1.3) * jitter
            return (v * 10).rounded() / 10
        }
    }

    /// `trend` with its final point pinned, so a headline number other demo
    /// cards are written against lands exactly where they expect it. The
    /// jitter otherwise moves the last point: the unpinned device series ended
    /// at 527 while every hand-written count below adds up to 524.
    static func trend(start: Double, end: Double, jitter: Double = 6, n: Int = 26,
                      pinnedLast: Double) -> [Double] {
        Array(trend(start: start, end: end, jitter: jitter, n: n).dropLast()) + [pinnedLast]
    }

    static let totalDevicesTrend = trend(start: 486, end: 524, jitter: 3.5, pinnedLast: 524)
    /// Canonical demo-mode fleet total. Used as the denominator for
    /// security-agent coverage, failing-rules subtitle, and any other
    /// "N of M" rendering. Derived from the end of `totalDevicesTrend`
    /// so all demo cards stay internally consistent.
    static let totalDevices: Int = Int((totalDevicesTrend.last ?? 524).rounded())

    /// Coverage of the demo fleet, rounded to one decimal like every tile.
    static func coverage(_ installed: Int) -> Double {
        (Double(installed) / Double(max(totalDevices, 1)) * 1000).rounded() / 10
    }

    /// Macs with the demo EDR agent connected. The EDR score card's latest
    /// point is derived from it so the tile and the agent card agree.
    private static let edrInstalled = 506
    /// Ends on the FileVault card's share of the fleet, `securityControls.fileVault`.
    private static let fileVaultTrend = trend(
        start: 78, end: 96, jitter: 2.2, pinnedLast: coverage(securityControls.fileVault))
    /// Ends on the Pass share of `complianceBands` (213 of the 502 Macs with
    /// data), the first baseline's rate, which is what a live summary records.
    /// It ended at 84.5%, more than the top failing rule's 134 failures allow.
    private static let complianceTrend = trend(start: 28, end: 42, jitter: 3, pinnedLast: 42.4)
    /// Macs out of contact over 30 days in the fleet inventory: what the Offline Outreach tiers
    /// add up to and the Overview's Stale tile shows. The series ends on it, unpinned it ended
    /// on 25.
    static let staleMacCount = fleetMacs.filter { $0.daysSinceContact > 30 }.count
    private static let staleTrend = trend(
        start: 48, end: 22, jitter: 4, pinnedLast: Double(staleMacCount))
    /// Ends on the share of `osDistribution` flagged current, so the On
    /// Current macOS card and the Overview donut agree.
    private static let osCurrentTrend = trend(
        start: 41, end: 73, jitter: 5,
        pinnedLast: osDistribution.filter(\.current).reduce(0) { $0 + $1.pct })
    private static let crowdstrikeTrend = trend(start: 82, end: 94, jitter: 2.8,
                                                pinnedLast: coverage(edrInstalled))
    private static let patchTrend = trend(start: 62, end: 84, jitter: 4)
    /// Ends on the Security Posture ring's score: a summary scores the same factors from
    /// the same `pro report security` counts (`securityControls`).
    private static let securityScoreTrend = trend(
        start: 88, end: 96, jitter: 0.8, pinnedLast: securityScoreValue)

    /// Each control's card ends on its share of the fleet in `securityControls`, the
    /// counts the Security Posture screen shows.
    private static let sipTrend = trend(
        start: 94, end: 99.8, jitter: 0.4, pinnedLast: coverage(securityControls.sip))
    private static let firewallTrend = trend(
        start: 86, end: 92, jitter: 1.2, pinnedLast: coverage(securityControls.firewall))
    private static let gatekeeperTrend = trend(
        start: 93, end: 97.7, jitter: 0.8, pinnedLast: coverage(securityControls.gatekeeper))

    static let stabilityTrend: [Double] = complianceTrend.indices.map { idx in
        let total = Int((totalDevicesTrend[safe: idx] ?? totalDevicesTrend.last ?? 1).rounded())
        return TrendSeries.stabilityIndex(
            compliancePct: complianceTrend[safe: idx],
            patchPct: patchTrend[safe: idx] ?? 0,
            staleCount: Int((staleTrend[safe: idx] ?? 0).rounded()),
            totalDevices: max(total, 1)
        ) ?? 0
    }

    /// Demo data for mSCP band trend represents total devices with data.
    /// Ends on the `complianceBands` total (502), and stays below the fleet
    /// every week; unpinned, it ended at 527, more Macs than the fleet has.
    private static let mscpBandTrend = trend(start: 460, end: 502, jitter: 8, pinnedLast: 502)

    /// Active Macs: the fleet minus its stale Macs. A live summary counts the Macs with a date
    /// within the stale days (`DailySummary.activeDeviceCount`), and the two agree here because
    /// no demo Mac lacks a usable date or a Jamf binary. Ends at 498, the 524-Mac fleet less the
    /// 26 the Stale card shows.
    static let activeDevicesTrend: [Double] = totalDevicesTrend.indices.map { i in
        totalDevicesTrend[i].rounded() - (staleTrend[safe: i] ?? 0).rounded()
    }

    /// The four security controls every demo screen that counts them uses, out
    /// of the 524-Mac fleet. FileVault ends the FileVault trend (97.9%).
    struct SecurityControls: Sendable {
        let total: Int
        let fileVault: Int
        let sip: Int
        let firewall: Int
        let gatekeeper: Int

        /// Macs of the fleet with `control` on.
        func onCount(_ control: SecurityControl) -> Int {
            switch control {
            case .fileVault: fileVault
            case .sip: sip
            case .firewall: firewall
            case .gatekeeper: gatekeeper
            }
        }
    }
    static let securityControls = SecurityControls(
        total: 524, fileVault: 513, sip: 524, firewall: 482, gatekeeper: 512)

    /// iPads and iPhones in the demo fleet — Mobile Devices' demo inventory has 25.
    static let mobileDeviceCount = 25

    static let trends: [TrendSeries.Metric: [Double]] = [
        .managedDevices:  totalDevicesTrend,
        .activeDevices:   activeDevicesTrend,
        .stability:       stabilityTrend,
        .fileVault:       fileVaultTrend,
        .compliance:      complianceTrend,
        .stale:           staleTrend,
        .osCurrent:       osCurrentTrend,
        .edrAgent:        crowdstrikeTrend,
        .patch:           patchTrend,
        .securityScore:   securityScoreTrend,
        .mscpBandTrend:   mscpBandTrend,
        .sip:             sipTrend,
        .firewall:        firewallTrend,
        .gatekeeper:      gatekeeperTrend,
    ]

    /// Labelled the way the live Overview labels a version ("macOS 15.4"), so the
    /// demo legend reads as a live one does.
    static let osDistribution: [OSDistribution] = {
        let rows: [(version: String, count: Int, pct: Double, current: Bool)] = [
            ("macOS 15.4", 287, 54.8, true), ("macOS 15.3.2", 98, 18.7, true),
            ("macOS 14.7.4", 84, 16.0, false), ("macOS 13.7.6", 38, 7.2, false),
            ("macOS 12.7.6", 17, 3.2, false),
        ]
        let colors = ChartPalette.hexes(for: .version, keys: rows.map(\.version), scheme: .dark)
        return zip(rows, colors).map { row, hex in
            OSDistribution(version: row.version, count: row.count, pct: row.pct,
                           colorHex: hex, current: row.current,
                           release: String(row.version.dropFirst("macOS ".count)))
        }
    }()

    static let securityAgents: [SecurityAgent] = [
        .init(name: "CrowdStrike Falcon",  installed: edrInstalled, pct: coverage(edrInstalled),
              column: "CrowdStrike Falcon - Status", trend: .up),
        .init(name: "1Password",           installed: 502, pct: 95.8, column: "1Password 8 - Installed", trend: .up),
        .init(name: "Splunk Forwarder",    installed: 451, pct: 86.1, column: "Splunk - Forwarder Status", trend: .flat),
        .init(name: "Beyond Identity",     installed: 423, pct: 80.7, column: "Beyond Identity - Enrolled", trend: .up),
        .init(name: "Tailscale",           installed: 389, pct: 74.2, column: "Tailscale - Connected", trend: .up),
    ]

    /// Band colors come from `ComplianceBandingService.Band`, the one source the app and
    /// the workbook share.
    static let complianceBands: [ComplianceBand] = {
        typealias Band = ComplianceBandingService.Band
        return [
            .init(label: "Pass", range: "0", count: 213, pct: 42.4, colorHex: Band.pass.colorHex),
            .init(label: "Low (1–10)", range: "1–10", count: 167, pct: 33.3,
                  colorHex: Band.low.colorHex),
            .init(label: "Med-Low (11–30)", range: "11–30", count: 74, pct: 14.7,
                  colorHex: Band.medLow.colorHex),
            .init(label: "Medium (31–50)", range: "31–50", count: 31, pct: 6.2,
                  colorHex: Band.medium.colorHex),
            .init(label: "High (>50)", range: "51+", count: 17, pct: 3.4,
                  colorHex: Band.high.colorHex),
        ]
    }()

    static let topFailingRules: [FailingRule] = [
        .init(ruleID: "os_sudo_log_enforce",                  fails: 134, baseline: "NIST 800-53r5 Mod"),
        .init(ruleID: "audit_acls_files_configure",           fails: 121, baseline: "NIST 800-53r5 Mod"),
        .init(ruleID: "system_settings_smbd_disable",         fails:  88, baseline: "NIST 800-53r5 Mod"),
        .init(ruleID: "pwpolicy_account_inactivity_enforce",  fails:  74, baseline: "NIST 800-53r5 Mod"),
        .init(ruleID: "audit_failure_halt",                   fails:  52, baseline: "NIST 800-53r5 Mod"),
        .init(ruleID: "system_settings_screensaver_password", fails:  41, baseline: "NIST 800-53r5 Mod"),
        .init(ruleID: "icloud_drive_disable",                 fails:  29, baseline: "NIST 800-53r5 Mod"),
    ]

    /// A local date in 2026, built like `referenceDate`. The Next Run and Last Run columns sort by
    /// these, not by parsing the text, which `scheduledRuns` prints in the Mac's region.
    private static func scheduleDate(_ month: Int, _ day: Int, _ hour: Int, _ minute: Int) -> Date {
        Calendar(identifier: .gregorian).date(
            from: DateComponents(year: 2026, month: month, day: day, hour: hour, minute: minute)
        ) ?? referenceDate
    }

    private static let scheduleSeeds: [Schedule] = [
        .init(name: "Weekly Executive Report", profile: "meridian-prod", schedule: "Monday · 07:00",
              cadence: "weekly", mode: .jamfCLIFull, next: "", last: "",
              lastStatus: .ok, artifacts: ["xlsx", "html", "csv"], enabled: true,
              nextDate: scheduleDate(4, 27, 7, 0), lastDate: scheduleDate(4, 20, 7, 2)),
        .init(name: "Daily Snapshot Collection", profile: "meridian-prod", schedule: "Daily · 06:00",
              cadence: "daily", mode: .snapshotOnly, next: "", last: "",
              lastStatus: .ok, artifacts: [], enabled: true,
              nextDate: scheduleDate(4, 26, 6, 0), lastDate: scheduleDate(4, 25, 6, 1)),
        .init(name: "Monthly School Device Report", profile: "meridianedu", schedule: "1st · 06:00",
              cadence: "monthly", mode: .jamfCLIFull, next: "", last: "",
              lastStatus: .ok, artifacts: ["xlsx"], enabled: true,
              nextDate: scheduleDate(5, 1, 6, 0), lastDate: scheduleDate(4, 1, 6, 3)),
        .init(name: "Daily School Snapshot", profile: "meridianedu", schedule: "Daily · 05:30",
              cadence: "daily", mode: .snapshotOnly, next: "", last: "",
              lastStatus: .ok, artifacts: [], enabled: true,
              nextDate: scheduleDate(4, 26, 5, 30), lastDate: scheduleDate(4, 25, 5, 30)),
        .init(name: "Mobile Inventory (iPad)", profile: "meridian-prod", schedule: "Weekdays · 07:30",
              cadence: "weekdays", mode: .jamfCLIOnly, next: "", last: "",
              lastStatus: .warn, artifacts: ["xlsx"], enabled: true,
              nextDate: scheduleDate(4, 27, 7, 30), lastDate: scheduleDate(4, 24, 7, 33)),
        .init(name: "Quarterly Audit Pull", profile: "meridian-sandbox", schedule: "Disabled",
              cadence: "monthly", mode: .jamfCLIFull, next: "", last: "",
              lastStatus: .ok, artifacts: ["xlsx", "csv"], enabled: false,
              nextDate: nil, lastDate: scheduleDate(1, 1, 6, 11)),
    ]

    /// The demo's schedule rows with their times printed like a real workspace's.
    static let scheduledRuns: [Schedule] = scheduleSeeds.map { seed in
        var row = seed
        row.next = seed.nextDate.map(FileDisplay.shortDate) ?? "—"
        row.last = seed.lastDate.map(FileDisplay.shortDate) ?? "—"
        return row
    }

    static let cliProfiles: [JamfCLIProfile] = [
        // Hostnames use the reserved `.example` TLD (RFC 6761) so they cannot
        // resolve and so don't leak real tenant relationships if the binary is
        // disassembled (`strings` would otherwise show real `*.jamfcloud.com`
        // hosts that map to live Jamf infrastructure — security audit TA-03).
        // Every name is Meridian-prefixed: a demo profile named like a real one
        // ("dummy", "prod") would switch the demo onto that real workspace.
        .init(name: "meridian-prod", url: "meridian.jamfcloud.example", schedules: 3, status: .ok,
              authMethod: "oauth2", product: .pro),
        .init(name: "meridianedu", url: "meridian-edu.jamfschool.example", schedules: 2,
              status: .ok, authMethod: "apikey", product: .school),
        .init(name: "meridian-sandbox", url: "sandbox.jamfcloud.example", schedules: 1,
              status: .idle, authMethod: "oauth2", product: .pro),
        .init(name: "meridian-msp", url: "prod-msp.jamfcloud.example", schedules: 0,
              status: .idle, authMethod: "oauth2", product: .pro),
    ]

    /// The demo Platform API connection: meridian-prod, the one demo workspace with a Platform
    /// API slot, so the sidebar menu shows a grouped section in demo mode. The ID is a placeholder.
    static let connections: [Connection] = [
        Connection(
            id: UUID(uuidString: "00000000-0000-0000-0000-00000000DE01") ?? UUID(),
            name: "Meridian Platform", region: .us, level: .environment,
            members: [
                .init(profile: org.profile, scopeID: "demo-environment-prod",
                      label: "Production", product: .pro),
            ],
            createdAt: Date(timeIntervalSince1970: 0)),
    ]

    /// Macs in the demo profile at `index` of `cliProfiles`: meridian-prod is the
    /// 524-Mac fleet every demo screen describes, and each later profile is 37
    /// smaller. Fleet's cards and the profile menu both read this.
    static func deviceCount(forProfileAt index: Int) -> Int {
        max(totalDevices - index * 37, 0)
    }

    /// The Macs the sidebar badge and Fleet show for the profile at `index` under `scope`: the
    /// newest summary's total. Only the School district has unmanaged Macs.
    static func deviceCount(forProfileAt index: Int, scope: FleetScope) -> Int {
        let isSchool = cliProfiles.indices.contains(index)
            && environmentProducts(for: cliProfiles[index].name).isSchool
        return isSchool
            ? scopedSchoolSummary(scope)?.totalDevices ?? deviceCount(forProfileAt: index)
            : deviceCount(forProfileAt: index)
    }

    static let customEAs: [CustomEA] = [
        .init(name: "Disk Usage", column: "Boot Drive Percentage Full", type: .percentage, warn: 80, crit: 90),
        .init(name: "macOS Version", column: "Operating System Version", type: .version, currentVersions: ["15.4", "15.3.2"]),
        .init(name: "Identity Cert Expiration", column: "Identity Certificate - Expiration Date", type: .date, warningDays: 60),
        .init(name: "FileVault Status", column: "FileVault 2 - Status", type: .boolean, trueValue: "Encrypted"),
        .init(name: "Patch Agent Status", column: "Patch Management - Agent Status", type: .text),
    ]

    static let deviceSample: [DeviceRow] = [
        .init(name: "MERIDIAN-JS-MBP", serial: "C02XK9PHJG5J", os: "15.4",   user: "j.silva@meridian.health",       dept: "Engineering", lastSeen: "2 min ago",  fileVault: true,  fails: 0,  model: "MacBook Pro 14\""),
        .init(name: "MERIDIAN-RC-MBA", serial: "FVFXK7H8Q6L4", os: "15.3.2", user: "r.chen@meridian.health",        dept: "Design",      lastSeen: "12 min ago", fileVault: true,  fails: 3,  model: "MacBook Air 13\""),
        .init(name: "MERIDIAN-AT-MBP", serial: "C02ZL3M9KM7H", os: "15.4",   user: "a.thompson@meridian.health",    dept: "Clinical",    lastSeen: "1 hr ago",   fileVault: true,  fails: 0,  model: "MacBook Pro 16\""),
        .init(name: "MERIDIAN-DK-MBA", serial: "FVFYK2N5P8R3", os: "14.7.4", user: "d.kim@meridian.health",         dept: "Finance",     lastSeen: "3 hr ago",   fileVault: true,  fails: 12, model: "MacBook Air 15\""),
        .init(name: "MERIDIAN-MR-MBP", serial: "C02ZM4P7QN9K", os: "15.4",   user: "m.rodriguez@meridian.health",   dept: "IT",          lastSeen: "5 hr ago",   fileVault: true,  fails: 0,  model: "MacBook Pro 14\""),
        .init(name: "MERIDIAN-LV-MBA", serial: "FVFXJ8L2R4M7", os: "13.7.6", user: "l.vasquez@meridian.health",     dept: "Operations",  lastSeen: "8 hr ago",   fileVault: false, fails: 47, model: "MacBook Air 13\""),
        .init(name: "MERIDIAN-PT-MBP", serial: "C02YK1N6P3Q8", os: "15.3.2", user: "p.tanaka@meridian.health",      dept: "Research",    lastSeen: "16 days",    fileVault: true,  fails: 18, model: "MacBook Pro 14\""),
        .init(name: "MERIDIAN-BS-MM",  serial: "FVFZL5M8N2K6", os: "15.4",   user: "b.singh@meridian.health",       dept: "Engineering", lastSeen: "1 hr ago",   fileVault: true,  fails: 0,  model: "Mac mini M4"),
    ]

    static let patchTitleSummary: [PatchTitleSummary] = [
        .init(title: "Google Chrome", latestVersion: "124.0.6367.119", compliant: 471, total: 524, complianceLabel: "89.9%"),
        .init(title: "Mozilla Firefox", latestVersion: "125.0.2", compliant: 436, total: 488, complianceLabel: "89.3%"),
        .init(title: "Jamf Self Service for macOS", latestVersion: "11.4.1", compliant: 514, total: 524, complianceLabel: "98.1%"),
        zoomPatchTitle,
    ]

    static let deviceInventory: [DeviceInventoryRecord] = [
        inventoryDevice(
            id: "C02XK9PHJG5J", name: "MERIDIAN-JS-MBP", serial: "C02XK9PHJG5J",
            os: "15.4", model: "MacBook Pro 14\"", user: "j.silva",
            email: "j.silva@meridian.health", dept: "Engineering", days: 0,
            fileVault: "Encrypted", patchFailures: []
        ),
        inventoryDevice(
            id: "FVFXK7H8Q6L4", name: "MERIDIAN-RC-MBA", serial: "FVFXK7H8Q6L4",
            os: "15.3.2", model: "MacBook Air 13\"", user: "r.chen",
            email: "r.chen@meridian.health", dept: "Design", days: 0,
            fileVault: "Encrypted",
            patchFailures: [
                .init(title: "Mozilla Firefox", status: "Retrying", date: "2026-04-25", latestVersion: "125.0.2"),
            ]
        ),
        inventoryDevice(
            id: "C02ZL3M9KM7H", name: "MERIDIAN-AT-MBP", serial: "C02ZL3M9KM7H",
            os: "15.4", model: "MacBook Pro 16\"", user: "a.thompson",
            email: "a.thompson@meridian.health", dept: "Clinical", days: 0,
            fileVault: "Encrypted", patchFailures: []
        ),
        inventoryDevice(
            id: "FVFYK2N5P8R3", name: "MERIDIAN-DK-MBA", serial: "FVFYK2N5P8R3",
            os: "14.7.4", model: "MacBook Air 15\"", user: "d.kim",
            email: "d.kim@meridian.health", dept: "Finance", days: 0,
            fileVault: "Encrypted",
            patchFailures: [
                .init(title: "Google Chrome", status: "Failed", date: "2026-04-25", latestVersion: "124.0.6367.119"),
                .init(title: "Zoom Workplace", status: "Pending", date: "2026-04-24", latestVersion: "6.0.2"),
            ]
        ),
        inventoryDevice(
            id: "C02ZM4P7QN9K", name: "MERIDIAN-MR-MBP", serial: "C02ZM4P7QN9K",
            os: "15.4", model: "MacBook Pro 14\"", user: "m.rodriguez",
            email: "m.rodriguez@meridian.health", dept: "IT", days: 0,
            fileVault: "Encrypted", patchFailures: []
        ),
        inventoryDevice(
            id: "FVFXJ8L2R4M7", name: "MERIDIAN-LV-MBA", serial: "FVFXJ8L2R4M7",
            os: "13.7.6", model: "MacBook Air 13\"", user: "l.vasquez",
            email: "l.vasquez@meridian.health", dept: "Operations", days: 0,
            fileVault: "Not Enabled",
            patchFailures: [
                .init(title: "Google Chrome", status: "Retrying", date: "2026-04-25", latestVersion: "124.0.6367.119"),
                .init(title: "Mozilla Firefox", status: "Failed", date: "2026-04-25", latestVersion: "125.0.2"),
                .init(title: "Jamf Self Service for macOS", status: "Pending", date: "2026-04-24", latestVersion: "11.4.1"),
            ]
        ),
        inventoryDevice(
            id: "C02YK1N6P3Q8", name: "MERIDIAN-PT-MBP", serial: "C02YK1N6P3Q8",
            os: "15.3.2", model: "MacBook Pro 14\"", user: "p.tanaka",
            email: "p.tanaka@meridian.health", dept: "Research", days: 16,
            fileVault: "Encrypted",
            patchFailures: [
                .init(title: "Mozilla Firefox", status: "Retrying", date: "2026-04-21", latestVersion: "125.0.2"),
            ]
        ),
        inventoryDevice(
            id: "FVFZL5M8N2K6", name: "MERIDIAN-BS-MM", serial: "FVFZL5M8N2K6",
            os: "15.4", model: "Mac mini M4", user: "b.singh",
            email: "b.singh@meridian.health", dept: "Engineering", days: 0,
            fileVault: "Encrypted", patchFailures: []
        ),
    ]

    static let deviceSnapshot = DeviceInventorySnapshot(
        devices: deviceInventory.enumerated().map {
            var record = $1
            record.management = managementFacts(index: $0)
            // `fleetMacs`' ID for the same Mac, so the per-Mac section findings join here.
            record.jamfID = String(1001 + $0)
            record.udid = macUDID(jamfID: String(1001 + $0))
            return record
        },
        patchTitles: patchTitleSummary,
        sourceFiles: [
            "~/Jamf-Reports/meridian-prod/Generated Reports/automation_inventory_meridian-prod_2026-04-25_060155.csv",
            "~/Jamf-Reports/meridian-prod/jamf-cli-data/patch-device-failures/patch-device-failures_2026-04-25T060155.json",
        ],
        warnings: [],
        generatedDate: Calendar.current.date(from: DateComponents(year: 2026, month: 4, day: 25, hour: 6, minute: 1)),
        isDemo: true,
        judging: .now(referenceDate)
    )

    private static func inventoryDevice(
        id: String,
        name: String,
        serial: String,
        os: String,
        model: String,
        user: String,
        email: String,
        dept: String,
        days: Int,
        fileVault: String,
        patchFailures: [DevicePatchFailure]
    ) -> DeviceInventoryRecord {
        let host = 20 + serial.utf8.reduce(0) { ($0 &* 31 &+ Int($1)) % 200 }
        return DeviceInventoryRecord(
            id: id,
            name: name,
            serial: serial,
            osVersion: os,
            model: model,
            user: user,
            email: email,
            department: dept,
            building: "HQ",
            site: "Meridian East",
            ipAddress: "10.42.\(days + 10).\(host)",
            assetTag: "MH-\(String(serial.suffix(4)))",
            managedState: "Managed",
            // Taken from `referenceDate`, a local time: the fixed UTC strings these
            // replace fell after the demo's "now" in many time zones.
            lastContact: days == 0 ? timestamp(minutesBefore: 47) : "\(days) days ago",
            lastInventory: timestamp(minutesBefore: 0),
            daysSinceContact: days,
            checkInDaysAsOf: referenceDate,
            stale: days > 30,
            fileVault: fileVault,
            sip: "Enabled",
            firewall: "Enabled",
            gatekeeper: "Enabled",
            bootstrapToken: "Escrowed",
            patchFailures: patchFailures,
            source: "demo"
        )
    }
}
