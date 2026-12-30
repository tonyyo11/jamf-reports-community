import Foundation
import Synchronization
import CryptoKit

// MARK: - CoreDashboard

/// Swift port of the Python `CoreDashboard` class.
/// Generates Excel sheets from cached jamf-cli JSON snapshots. No CSV required.
///
/// Each `write*` method is a single sheet. Methods follow the Python naming convention
/// exactly so diffs against the Python source are readable.
struct CoreDashboard: Sendable {

    let config: ReportConfig
    let dataDir: URL
    let workbook: Workbook
    /// Provenance captured at run start. Injected by the caller (e.g. `ReportEngine`).
    /// When nil, the Cover sheet shows placeholder values for provenance fields.
    let provenance: Provenance?
    /// GUI-generate-only AI executive narrative (F3). nil (the default) writes
    /// no AI block on the Executive Summary sheet — headless callers never set it.
    let aiNarrative: String?
    /// The generate run's log, for a sheet's `[warn]` line. Nil writes to stdout only.
    let onLine: (@Sendable (CLIBridge.LogLine) -> Void)?
    /// The admin-hygiene sources this Mac collects (`SharedConfigPin.collectOptIn`); the Server
    /// and Admin Health tab shows only these.
    let optInKinds: Set<String>
    /// The Audit Summary adds the `audit-platform` rows (`AuditRows.includesPlatform`).
    let includesPlatformAudit: Bool
    /// A confirmed Protect-only workspace: the plan is the Cover and the Protect tabs
    /// (`protectOnlySheetIDs`), since every other tab reads Jamf Pro data the workspace has none of.
    let protectOnly: Bool
    /// The generate run's one time, so the tabs of a workbook agree on days left.
    let now: Date
    /// When the report began, the latest day its device ages can count to. A scheduled run's
    /// `now` is its start, before the collect.
    let run: Date
    private let macJudgingCache = OnceCache<JudgingDate>()
    private let mobileJudgingCache = OnceCache<JudgingDate>()
    /// Shared by the copies of this struct that `sheetPlan`'s closures hold.
    private let hardwareIndex = OnceCache<[String: Bool]>()
    /// The `computers` snapshot's dates, read once for every sheet that grades by the stale rule.
    private let computerDateIndex = OnceCache<ComputerDateIndex?>()
    /// Patch Velocity, Patch Version History and its footer share one read of the history.
    private let patchHistoryCache = OnceCache<PatchHistory>()
    /// Each snapshot read once per report: the sheets read `computers` about seven times.
    private let snapshotData = SnapshotDataCache()
    /// Protect agent currency, measured once per report on the computers file the tabs read.
    private let protectAgents = OnceCache<ProtectAgentHealthLoader.Result?>()
    /// Set when the computers file is there but did not decode.
    private let protectAgentsUnread = OnceCache<Bool>()
    /// What the fleet scope counts (`CoreDashboard+FleetScope`), decided once per report; nil
    /// with the switch off, so a report with it off reads nothing extra.
    private let scopeRunCache = OnceCache<SummaryScopeRun?>()
    var scopeRun: SummaryScopeRun? {
        // The unmanaged scope counts Jamf Pro rows; a Protect-only run's would be leftovers.
        protectOnly ? nil : scopeRunCache.value { makeScopeRun() }
    }
    private let scopeNoteCache = OnceCache<FleetScopeNote?>()
    /// What the scope left out, for the cells and prompts that say so; nil with the switch off.
    var scopeNote: FleetScopeNote? { scopeNoteCache.value { makeScopeNote() } }
    private let scopeNoteEnglishCache = OnceCache<String?>()
    /// The same in English, written under a sheet's title; nil with the switch off. Built under
    /// the English scope here, not Englished from `scopeNote`: its whole-fleet figure names are
    /// made with `L` when the note is built, so a build in the app's language keeps them.
    var scopeNoteText: String? {
        if Localization.isEnglishOnly { return scopeNote?.text }
        return scopeNoteEnglishCache.value { Localization.english { makeScopeNote()?.text } }
    }

    init(
        config: ReportConfig,
        dataDir: URL,
        workbook: Workbook,
        provenance: Provenance? = nil,
        aiNarrative: String? = nil,
        onLine: (@Sendable (CLIBridge.LogLine) -> Void)? = nil,
        optInKinds: Set<String> = [],
        includesPlatformAudit: Bool = false,
        protectOnly: Bool = false,
        now: Date = Date(),
        run: Date? = nil
    ) {
        self.now = now
        self.run = run ?? now
        self.onLine = onLine
        self.optInKinds = optInKinds
        self.includesPlatformAudit = includesPlatformAudit
        self.protectOnly = protectOnly
        self.config = config
        self.dataDir = dataDir
        self.workbook = workbook
        self.provenance = provenance
        self.aiNarrative = aiNarrative
    }

    private var orgName: String { config.branding?.resolvedOrgName ?? "" }

    // MARK: - Sheet plan

    /// Ordered list of jamf-cli-driven sheet names and write closures.
    ///
    /// **Order matters** — this sequence sets the Excel tab order the user sees. Do not
    /// reorder existing sheets without updating `SheetOrderTests.swift` (which pins this
    /// contract) and verifying the new order is intentional.
    ///
    /// **Structure:** exec-priority sheets (Cover → Audit Summary) come first so directors
    /// find key numbers in the first seven tabs. Inventory, configuration health, device
    /// health, update/patch details, platform/DDM, and Protect blocks follow in that order.
    ///
    /// **All sheets in this plan are always included** — they gracefully skip (write a
    /// "no data" placeholder) when the underlying jamf-cli data is absent or malformed.
    /// `sheets.only` / `skip` / `order` are applied by `SheetRegistry.writeSelected` and
    /// `Workbook.arrange(by:)`.
    ///
    /// **Adding a new sheet:** append to the appropriate group comment, update the group
    /// range comment (e.g., "sheets 28–32"), and add a corresponding test in
    /// `SheetOrderTests.swift`.
    var sheetPlan: [(name: String, write: () throws -> Void)] {
        if protectOnly { return [("Cover", writeCoverSheet)] + protectSheetPlan }
        let leading: [(name: String, write: () throws -> Void)] = [
            // --- Framing / exec-priority (sheets 1–8) ---
            ("Executive Summary", writeExecutiveSummary),
            ("Cover", writeCoverSheet),
            ("Compliance Posture", writeCompliancePosture),
            ("Fleet Overview", writeOverview),
            ("Security Posture", writeSecurity),
            ("Patch Compliance", writePatch),
            ("Device Compliance", writeDeviceCompliance),
            ("Audit Summary", writeAuditSummary),
            // --- Inventory & hardware (sheets 9–12) ---
            ("Inventory Summary", writeInventorySummary),
            ("Hardware Models", writeHardwareModels),
            ("Mobile Fleet Summary", writeMobileFleetSummary),
            ("Mobile Inventory", writeMobileInventory),
            // --- Configuration health (sheets 13–21) ---
            ("Policy Health", writePolicyHealth),
            ("Profile Status", writeProfileStatus),
            ("Mobile Config Profiles", writeMobileConfigProfiles),
            ("App Status", writeAppStatus),
            ("Software Installs", writeSoftwareInstalls),
            ("Package Lifecycle", writePackageLifecycle),
            ("EA Coverage", writeEACoverage),
            ("EA Definitions", writeEADefinitions),
            ("Environment Stats", writeEnvironmentStats),
            // --- Device health (sheets 22–24) ---
            ("Check-in Health", writeCheckinHealth),
            ("Management Health", writeManagementHealth),
            ("Active Devices", writeActiveDevices),
            ("Fleet Drift", writeFleetDrift),
            ("Group Hygiene", writeGroupHygiene),
            // --- Update & patch details (sheets 25–28) ---
            ("Patch Failures", writePatchFailures),
            ("Update Status", writeUpdateStatus),
            ("Update Failures", writeUpdateFailures),
            ("Smart Groups", writeSmartGroups),
            // --- Platform / DDM (sheets 29–34, optional) ---
            ("Compliance Devices", writeComplianceDevices),
            ("Compliance Rules", writeComplianceRules),
            ("DDM Status", writeDDMStatus),
            ("Blueprint Status", writeBlueprintStatus),
            ("DDM Device Status", writeDDMDeviceStatus),
            ("MDM Command Health", writeMDMCommandHealth),
        ]
        let trailing: [(name: String, write: () throws -> Void)] = [
            // --- Parity / detail sheets (sheets 41–44) ---
            ("Patch Summary Dashboard", writePatchSummaryDashboard),
            ("Patch Velocity", writePatchVelocity),
            ("Patch Version History", writePatchVersionHistory),
            ("Device Security State", writeDeviceSecurityState),
            ("Mobile Supervision Status", writeMobileSupervisionStatus),
            // --- OS currency (sheet 45) ---
            ("OS Currency", writeOSCurrency),
            // --- mSCP / STIG compliance (sheets 46–47) ---
            ("mSCP Compliance", writeMSCPCompliance),
            ("Compliance Trend", writeComplianceTrend),
            // --- Server and admin health ---
            (SheetID.serverAdminHealth.rawValue, writeServerAdminHealth),
            // --- Deployment health ---
            (SheetID.deploymentHealth.rawValue, writeDeploymentHealth),
            // --- Management settings (last core tab; EA and Charts tabs follow) ---
            (SheetID.managementSettings.rawValue, writeManagementSettings),
            // --- Action logs (opt-in; written only when switched on in Data Sources) ---
            (SheetID.actionLogs.rawValue, writeActionLogs),
        ]
        // --- Protect (sheets 35–40, optional) ---
        return leading + protectSheetPlan + trailing
    }

    /// The Protect tabs, also written into the Jamf School workbook (`SchoolDashboard`, 2.11).
    static let protectSheetNames = [
        "Protect Overview", "Protect Alerts", "Protect Computers",
        "Protect Plans", "Protect Settings", "Protect Threat Overview",
    ]

    /// What a confirmed Protect-only workbook holds, in tab order.
    static let protectOnlySheetIDs: [SheetID] = [
        .cover, .protectOverview, .protectAlerts, .protectComputers, .protectPlans,
        .protectSettings, .protectThreatOverview,
    ]
    static var protectOnlySheetNames: [String] { protectOnlySheetIDs.map(\.rawValue) }

    var protectSheetPlan: [(name: String, write: () throws -> Void)] {
        [
            ("Protect Overview", gatedOnProtect(writeProtectOverview)),
            ("Protect Alerts", gatedOnProtect(writeProtectAlerts)),
            ("Protect Computers", gatedOnProtect(writeProtectComputers)),
            ("Protect Plans", gatedOnProtect(writeProtectPlans)),
            (SheetID.protectSettings.rawValue, gatedOnProtect(writeProtectSettings)),
            ("Protect Threat Overview", gatedOnProtect(writeProtectThreatOverview)),
        ]
    }

    /// A Protect tab is written only while the environment has Protect
    /// (`EnvironmentProfiles.runsProtect`), as in the HTML report: a workspace that turned
    /// Protect off keeps its old `protect-*` snapshots on disk.
    private func gatedOnProtect(_ write: @escaping () throws -> Void) -> () throws -> Void {
        let enabled = EnvironmentProfiles.runsProtect(config)
        return {
            guard enabled else { throw CoreDashboardError.protectDisabled }
            try write()
        }
    }

    // MARK: - Sheet title helper

    func t(_ base: String) -> String {
        orgName.isEmpty ? base : "\(orgName) \u{2014} \(base)"
    }

    // MARK: - Fleet Overview
    // Source: `jamf-cli pro overview --output json`

    func writeOverview() throws {
        let data = try loadLatestJSON(names: ["overview"])
        let ws = workbook.addSheet("Fleet Overview")
        let ts = ISO8601Time.string(now)
        var row = ws.writeSheetHeader(title: t("Fleet Overview"),
                                      subtitle: "Generated: \(ts)", ncols: 4,
                                      scope: wholeFleetSheetNote(["Fleet Overview"]))
        ws.setColumnWidth(0, 0, 24)
        ws.setColumnWidth(1, 1, 42)
        ws.setColumnWidth(2, 2, 24)
        ws.setColumnWidth(3, 3, 20)

        let rows = extractOverviewRows(data)
        let hasStatus = rows.contains { !($0.status ?? "").isEmpty }
        let headers = hasStatus
            ? ["Section", "Resource", "Value", "Status"]
            : ["Section", "Resource", "Value"]
        for (col, header) in headers.enumerated() {
            ws.write(header, row: row, col: col, format: .header)
        }
        row += 1

        for item in rows {
            ws.write(item.section, row: row, col: 0, format: .cell)
            ws.write(item.resource, row: row, col: 1, format: .cell)
            ws.write(item.value?.stringValue ?? "", row: row, col: 2, format: .cell)
            if hasStatus {
                let fmt: CellFormat
                switch (item.status ?? "").lowercased() {
                case "red":    fmt = .red
                case "yellow": fmt = .yellow
                default:       fmt = .cell
                }
                ws.write(item.status ?? "", row: row, col: 3, format: fmt)
            }
            row += 1
        }
    }

    private func extractOverviewRows(_ raw: Any) -> [OverviewRow] {
        guard let items = raw as? [[String: Any]] else { return [] }
        return items.compactMap { dict -> OverviewRow? in
            guard let resource = dict["resource"] as? String else { return nil }
            let section = dict["section"] as? String ?? ""
            let value = dict["value"].map { raw -> AnyCodable in
                if let s = raw as? String { return AnyCodable(s) }
                if let i = raw as? Int { return AnyCodable(i) }
                if let d = raw as? Double { return AnyCodable(d) }
                if let b = raw as? Bool { return AnyCodable(b) }
                return AnyCodable(nil)
            }
            let status = dict["status"] as? String
            return OverviewRow(section: section, resource: resource, value: value, status: status)
        }
    }

    // MARK: - Security Posture
    // Source: `jamf-cli pro report security --output json`

    func writeSecurity() throws {
        // Migrated to typed decoder (SecurityReportItem). See migration recipe in
        // loadLatestTyped(names:as:) for the pattern.
        guard let items = loadLatestTyped(names: ["security"], as: [SecurityReportItem].self) else {
            throw CoreDashboardError.noCachedData(names: ["security"])
        }

        let ws = workbook.addSheet("Security Posture")
        let ts = ISO8601Time.string(now)
        var row = ws.writeSheetHeader(title: t("Security Posture"),
                                      subtitle: snapshotSubtitle(names: ["security"], generated: ts),
                                      ncols: 5, scope: scopeNoteText)
        ws.setColumnWidth(0, 0, 28)
        ws.setColumnWidth(1, 1, 20)
        ws.setColumnWidth(2, 2, 12)
        ws.setColumnWidth(3, 3, 12)

        var summaryData: SecuritySummaryData?
        var osVersionRows: [SecurityOSVersion] = []

        for item in items {
            switch item {
            case .summary(let s): summaryData = s.data
            case .osVersion(let v): osVersionRows.append(v)
            case .device, .unknown: break
            }
        }

        // Summary block
        if let s = summaryData {
            let basis = securityBasis(items: items)
            let fleet = basis?.shares
            let total = basis?.total ?? s.totalDevices ?? 0
            // Through the fleet counts: "—" where no Mac reported the control.
            func onLabel(_ control: SecurityControl, _ reported: Int?) -> String {
                guard let fleet else { return percentLabel(reported, total: total) }
                return fleet.onCount(control, reported: reported)
                    .map { percentLabel($0, total: total) } ?? "—"
            }
            var fields: [(String, String)] = [
                ("Total Computers",
                 (keptMacTotal ?? s.totalDevices).map { "\($0)" } ?? "\u{2014}"),
                ("FileVault Encrypted", onLabel(.fileVault, s.fileVaultEncrypted)),
                ("Gatekeeper Enabled", onLabel(.gatekeeper, s.gatekeeperEnabled)),
                ("SIP Enabled", onLabel(.sip, s.sipEnabled)),
                ("Firewall Enabled", onLabel(.firewall, s.firewallEnabled)),
            ]
            if let n = fleet?.fileVaultOffHardwareEncrypted, n > 0 {
                fields.insert((SecurityFleetCounts.hardwareEncryptedRowLabel, "\(n)"), at: 2)
            }
            fields += notReportedFields(fleet)
            ws.write("Summary", row: row, col: 0, format: .header)
            ws.write("Count / %", row: row, col: 1, format: .header)
            row += 1
            for (label, value) in fields {
                ws.write(label, row: row, col: 0, format: .cell)
                ws.write(value, row: row, col: 1, format: .cell)
                row += 1
            }
            row += 1
        }

        // OS Version distribution
        if !osVersionRows.isEmpty {
            ws.write("OS Version", row: row, col: 0, format: .header)
            ws.write("Count", row: row, col: 1, format: .header)
            ws.write("Pct", row: row, col: 2, format: .header)
            row += 1
            let combined = OSVersionName.merged(osVersionRows.map {
                .init(version: $0.osVersion, count: $0.count, pct: OSVersionName.percent($0.pct))
            })
            for v in combined {
                ws.write(v.version, row: row, col: 0, format: .cell)
                ws.write(v.count, row: row, col: 1, format: .cell)
                ws.write(config.percentFormat.text(v.pct), row: row, col: 2, format: .cell)
                row += 1
            }
        }
    }

    // MARK: - Patch Compliance
    // Source: `jamf-cli pro report patch-status --output json`

    func writePatch() throws {
        // Migrated to typed decoder (PatchStatusRow). See migration recipe in
        // loadLatestTyped(names:as:) for the pattern.
        guard let items = loadLatestTyped(
            names: ["patch-status", "patch_status"],
            as: [PatchStatusRow].self
        ), !items.isEmpty else {
            throw CoreDashboardError.noCachedData(names: ["patch-status"])
        }

        // Load patch release dates if available — added as optional columns.
        // Uses dataDir directly (already the workspace's jamf-cli-data directory).
        // Backward compatible: no snapshot → columns render "—".
        let releaseRows = PatchReleaseDateService.load(dataDir: dataDir)
        let releaseLookup = PatchReleaseDateService.releaseDateLookup(from: releaseRows)
        let hasReleaseDates = !releaseLookup.isEmpty

        let ncols = hasReleaseDates ? 8 : 6
        let ws = workbook.addSheet("Patch Compliance")
        let ts = ISO8601Time.string(now)
        var row = ws.writeSheetHeader(title: t("Patch Compliance"),
                                      subtitle: snapshotSubtitle(names: ["patch-status", "patch_status"],
                                                                  generated: ts),
                                      ncols: ncols,
                                      scope: wholeFleetSheetNote(["Patch Compliance"]))
        ws.setColumnWidth(0, 0, 36)
        ws.setColumnWidth(1, 1, 10)
        ws.setColumnWidth(2, 2, 12)
        ws.setColumnWidth(3, 3, 12)
        ws.setColumnWidth(4, 4, 14)
        ws.setColumnWidth(5, 5, 14)
        if hasReleaseDates {
            ws.setColumnWidth(6, 6, 16)
            ws.setColumnWidth(7, 7, 14)
        }

        var headers = ["Title", "Latest", "On Latest", "On Other", "Total", "Compliance %"]
        if hasReleaseDates { headers += ["Latest Released", "Days Behind"] }
        for (col, h) in headers.enumerated() { ws.write(h, row: row, col: col, format: .header) }
        row += 1

        for item in items {
            ws.write(item.title, row: row, col: 0, format: .cell)
            ws.write(item.latest, row: row, col: 1, format: .cell)
            ws.write(item.onLatest, row: row, col: 2, format: .cell)
            ws.write(item.onOther, row: row, col: 3, format: .cell)
            ws.write(item.total, row: row, col: 4, format: .cell)
            ws.write(item.compliancePct, row: row, col: 5, format: colorForPctString(item.compliancePct))
            if hasReleaseDates {
                let releaseDate = releaseLookup[item.id] ?? ""
                ws.write(releaseDate.isEmpty ? "\u{2014}" : releaseDate, row: row, col: 6, format: .cell)
                // "Days Behind" is shown only for titles below 100% compliance,
                // matching Python's pct_value < 1.0 / secondary > 0 logic.
                let pct = PatchStatusService.parseCompliancePct(item.compliancePct)
                // A title with no devices (no share) is not a failure.
                let belowFull = (pct ?? 100.0) < 100.0 || item.onOther > 0
                if belowFull, let days = PatchReleaseDateService.daysBehind(releaseDate: releaseDate) {
                    ws.write(days, row: row, col: 7, format: .cell)
                } else {
                    ws.write("\u{2014}", row: row, col: 7, format: .cell)
                }
            }
            row += 1
        }
    }

    // MARK: - Patch Velocity
    // Source: dated `patch-status` snapshots + merged `patch-release-dates`.

    /// Patch adoption velocity — how fast each title reaches 50% / 90% adoption
    /// measured from its release date, built from dated `patch-status` history.
    ///
    /// Always writes (never `SheetSkippable`): when no dated history exists yet the
    /// sheet carries a single "No dated patch history yet" note row so the tab is
    /// present but honest. nils render "—" (never fabricated zeros). The top-titles
    /// trend chart embeds below the table when charts are enabled.
    func writePatchVelocity() throws {
        let velocities = patchHistory.velocities

        let ws = workbook.addSheet("Patch Velocity")
        let ts = ISO8601Time.string(now)
        var row = ws.writeSheetHeader(
            title: t("Patch Velocity"),
            subtitle: "Adoption speed vs. release date — Generated: \(ts)",
            ncols: 7
        )
        ws.setColumnWidth(0, 0, 36)
        ws.setColumnWidth(1, 1, 16)
        ws.setColumnWidth(2, 2, 12)
        ws.setColumnWidth(3, 3, 18)
        ws.setColumnWidth(4, 4, 12)
        ws.setColumnWidth(5, 5, 12)
        ws.setColumnWidth(6, 6, 12)

        guard !velocities.isEmpty else {
            ws.write("No dated patch history yet", row: row, col: 0, format: .cell)
            return
        }

        let headers = ["Title", "Released", "Days Behind", "Current Adoption %",
                       "Days to 50%", "Days to 90%", "Data Points"]
        for (col, header) in headers.enumerated() {
            ws.write(header, row: row, col: col, format: .header)
        }
        row += 1

        // Every row nil release date is indistinguishable from "everyone's on
        // time" — call it out so it isn't read as a clean bill of health.
        if velocities.allSatisfy({ $0.releaseDate == nil }) {
            ws.write(
                "Release dates unavailable — collect patch-release-dates to compute "
                    + "days-behind and adoption speed.",
                row: row, col: 0, format: .cell
            )
            row += 1
        }

        let dash = "\u{2014}"
        for v in velocities {
            ws.write(v.title, row: row, col: 0, format: .cell)
            ws.write(v.releaseDate.map { patchVelocityDateFormatter.string(from: $0) } ?? dash,
                     row: row, col: 1, format: .cell)
            ws.write(v.daysBehind.map { "\($0)" } ?? dash, row: row, col: 2, format: .cell)
            ws.write(v.adoptionPct.map { config.percentFormat.text($0) } ?? dash,
                     row: row, col: 3, format: .cell)
            ws.write(v.daysTo50.map { "\($0)" } ?? dash, row: row, col: 4, format: .cell)
            ws.write(v.daysTo90.map { "\($0)" } ?? dash, row: row, col: 5, format: .cell)
            ws.write("\(v.series.count)", row: row, col: 6, format: .cell)
            row += 1
        }

        embedPatchVelocityChart(ws: ws, row: &row, velocities: velocities)
    }

    // MARK: - Patch Version History
    // Source: dated `patch-status` snapshots, the `patch-version-dates` sidecar and the
    // dated `patch-release-dates` snapshots.

    /// One row per version window: each stretch of days Jamf reported a version as the
    /// title's latest, with its observed days to 50% and 90% from the release date. Then the
    /// fleet figure for the last 90 days. Versions with no window are counted in a footer.
    func writePatchVersionHistory() throws {
        let versions = patchHistory.versions
        guard !versions.isEmpty else {
            throw CoreDashboardError.nothingToShow("no patch-status history")
        }
        let ws = workbook.addSheet("Patch Version History")
        var row = ws.writeSheetHeader(
            title: t("Patch Version History"),
            subtitle: "Adoption of each version while it was the latest — Generated: "
                + ISO8601Time.string(now),
            ncols: 8)
        ws.setColumnWidth(0, 0, 36)
        ws.setColumnWidth(1, 7, 16)
        let headers = ["Title", "Version", "Released", "Window start", "Window end",
                       "Days to 50%", "Days to 90%", "Outcome"]
        for (col, header) in headers.enumerated() {
            ws.write(header, row: row, col: col, format: .header)
        }
        row += 1
        let dash = "\u{2014}"
        let day = patchVelocityDateFormatter
        for version in versions.sorted(by: Self.titleThenFirstWindow) {
            for window in version.windows {
                for (col, text) in Self.versionWindowCells(version, window, day: day, dash: dash)
                    .enumerated() {
                    ws.write(text, row: row, col: col, format: .cell)
                }
                row += 1
            }
        }
        row += 1
        ws.write(patchVersionFooter(versions), row: row, col: 0, format: .cell)
        row += 2
        for line in Self.fleetVersionLines(
            PatchVelocityBuilder.summary(versions, now: patchHistory.now)) {
            ws.write(line, row: row, col: 0, format: .cell)
            row += 1
        }
    }

    private static func titleThenFirstWindow(
        _ lhs: VersionVelocity, _ rhs: VersionVelocity
    ) -> Bool {
        let order = ReportOrder.compare(lhs.title, rhs.title)
        if order != .orderedSame { return order == .orderedAscending }
        let left: Date = lhs.windows.first?.start ?? .distantPast
        let right: Date = rhs.windows.first?.start ?? .distantPast
        return left < right
    }

    private static func versionWindowCells(
        _ version: VersionVelocity, _ window: VersionWindow, day: DateFormatter, dash: String
    ) -> [String] {
        let released: String = window.releaseDate.map { day.string(from: $0) } ?? dash
        let ended: String = window.end.map { day.string(from: $0) } ?? dash
        let to50: String = window.daysTo50.map { String($0) } ?? dash
        let to90: String = window.daysTo90.map { String($0) } ?? dash
        return [version.title, version.version, released, day.string(from: window.start),
                ended, to50, to90, window.outcome.label]
    }

    private var patchHistory: PatchHistory {
        patchHistoryCache.value {
            PatchVelocityBuilder.computeWithVersions(
                dataDir: dataDir, releaseRows: PatchReleaseDateService.load(dataDir: dataDir))
        }
    }

    /// How many defined versions never had a window, or why that is unknown.
    private func patchVersionFooter(_ versions: [VersionVelocity]) -> String {
        switch patchHistory.versionDates {
        case .absent:
            return "Release dates not read: the patch definitions have not been collected yet."
        case .unreadable:
            return "Release dates could not be read."
        case .rows(let rows, _, _):
            let windowed = Set(versions.map { "\($0.titleId)|\($0.version)" })
            let defined = Set(rows.compactMap { row in row.version.map { "\(row.titleId)|\($0)" } })
            let count = defined.subtracting(windowed).count
            return count == 1
                ? "1 defined version had no window in the history and is not listed."
                : "\(count) defined versions had no window in the history and are not listed."
        }
    }

    /// The fleet figure as plain lines, shared by the workbook tab and the HTML report.
    static func fleetVersionLines(_ summary: FleetVersionSummary) -> [String] {
        var lines = ["Last 90 days, counted in version windows:"]
        if let median = summary.median, let p90 = summary.p90 {
            lines.append("Days to 90% from release: median \(median), 90th percentile \(p90) "
                + "(\(summary.crossed) windows)")
        } else {
            let crossed = summary.crossed == 1
                ? "1 window reached 90%" : "\(summary.crossed) windows reached 90%"
            lines.append("Days to 90% from release: \(crossed), "
                + "fewer than \(FleetVersionSummary.minimumForMedian) needed for a median")
        }
        lines.append("Reached 90% with no release date: \(summary.noReleaseDate)")
        lines.append("Superseded before 90%: \(summary.superseded)")
        lines.append("Not yet at 90%: \(summary.notYet)")
        lines.append("Already at 90% when first seen: \(summary.alreadyAt90)")
        return lines
    }

    /// Embed a line chart of the five lowest-adoption titles' series below the table.
    /// Skipped when charts are disabled or embedding is off, or when no chart renders.
    private func embedPatchVelocityChart(
        ws: Worksheet, row: inout Int, velocities: [TitleVelocity]
    ) {
        let charts = config.charts
        guard charts?.enabled != false, charts?.embedInXlsx != false else { return }

        // Lowest current adoption first; only titles with a measured adoption + points.
        let ranked = velocities
            .filter { $0.adoptionPct != nil && !$0.series.isEmpty }
            .sorted { ($0.adoptionPct ?? 0) < ($1.adoptionPct ?? 0) }
            .prefix(5)
        guard ranked.count >= 1 else { return }

        let hexes = ChartPalette.hexes(for: .title, keys: ranked.map(\.title), scheme: .light)
        let series: [ChartSeries] = zip(ranked, hexes).map { v, hex in
            let points = v.series.map { (date: $0.date, value: $0.adoptionPct) }
            return ChartSeries(
                label: v.title, color: ChartPalette.cgColor(hex: hex), points: points)
        }
        guard let png = ChartRenderer.lineChart(
            series: series,
            yAxis: .percent,
            title: "Lowest-Adoption Titles — Adoption %",
            yLabel: "Percent of Macs on the latest version",
            asOf: ChartRenderer.newestPointDate(series)
        ) else { return }

        row += 1
        ws.insertImage(
            row: row, col: 0, data: png, filename: "patch_velocity.png",
            description: "Line chart of adoption over time for the lowest-adoption patch titles.")
        row += 20
    }

    /// Release-date display formatter for the Patch Velocity sheet (date-only, UTC).
    private var patchVelocityDateFormatter: DateFormatter { Self.utcDayFormatter }

    private static let utcDayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .iso8601)
        f.timeZone = TimeZone(identifier: "UTC")
        return f
    }()

    // MARK: - Patch Failures
    // Source: `jamf-cli pro report patch-status --scan-failures --output json`

    func writePatchFailures() throws {
        let names = Self.patchFailureKinds
        // The app writes `[]` for a clean scan, so `null` is a damaged file, as is any other
        // shape.
        guard let raw = try loadScan(names: names, accepts: { $0 is [[String: Any]] }),
              raw is [[String: Any]] else {
            try failUnreadableScan("Patch Failures", names: names, ncols: 8)
        }
        let ws = workbook.addSheet("Patch Failures")
        let ts = ISO8601Time.string(now)
        var row = ws.writeSheetHeader(title: t("Patch Failures"),
                                      subtitle: snapshotSubtitle(
                                          names: Self.patchFailureKinds,
                                          generated: ts),
                                      ncols: 8,
                                      scope: wholeFleetSheetNote(["Patch Failures"]))
        ws.setColumnWidth(0, 0, 30)
        ws.setColumnWidth(1, 1, 24)
        ws.setColumnWidth(2, 2, 16)
        ws.setColumnWidth(3, 3, 14)
        ws.setColumnWidth(4, 4, 16)
        ws.setColumnWidth(5, 5, 10)
        ws.setColumnWidth(6, 6, 24)

        let items = (raw as? [[String: Any]]) ?? []
        guard !items.isEmpty else { return }

        let headers = ["Policy", "Device", "Serial", "OS Version", "Status Date", "Attempt", "Last Action"]
        for (col, h) in headers.enumerated() { ws.write(h, row: row, col: col, format: .header) }
        row += 1

        for item in items {
            ws.write(item["policy"] as? String ?? "", row: row, col: 0, format: .cell)
            ws.write(item["device"] as? String ?? "", row: row, col: 1, format: .cell)
            ws.write(item["serial"] as? String ?? "", row: row, col: 2, format: .cell)
            ws.write(item["os_version"] as? String ?? "", row: row, col: 3, format: .cell)
            ws.write(item["status_date"] as? String ?? "", row: row, col: 4, format: .cell)
            ws.writeCount(asInt(item["attempt"]), row: row, col: 5, format: .cell)
            ws.write(item["last_action"] as? String ?? "", row: row, col: 6, format: .cell)
            row += 1
        }
    }

    // MARK: - Update Status
    // Source: `jamf-cli pro report update-status --output json`

    func writeUpdateStatus() throws {
        // Migrated to typed decoder (UpdateStatusReport). See migration recipe in
        // loadLatestTyped(names:as:) for the pattern.
        // NOTE: The JSON is a single-element array wrapping the envelope; decode as [T] and take first.
        guard let reports = loadLatestTyped(
            names: ["update-status", "update_status"],
            as: [UpdateStatusReport].self
        ), let report = reports.first else {
            throw CoreDashboardError.noCachedData(names: ["update-status"])
        }

        let ws = workbook.addSheet("Update Status")
        let ts = ISO8601Time.string(now)
        var row = ws.writeSheetHeader(title: t("Update Status"),
                                      subtitle: snapshotSubtitle(
                                          names: ["update-status", "update_status"],
                                          generated: ts),
                                      ncols: 4,
                                      scope: wholeFleetSheetNote(["Update Status"]))
        ws.setColumnWidth(0, 0, 28)
        ws.setColumnWidth(1, 1, 14)

        if report.total == 0, report.planTotal == 0, report.statusSummary.isEmpty,
           (report.planStateSummary ?? []).isEmpty {
            ws.write(Self.noUpdateDataText, row: row, col: 0, format: .cell)
            return
        }
        ws.write("Total Devices", row: row, col: 0, format: .cell)
        ws.write(report.total, row: row, col: 1, format: .cell)
        row += 1
        // A file without `plan_total` shows the dash the Updates screen shows, not 0 plans.
        ws.write("Total Plans", row: row, col: 0, format: .cell)
        if let planTotal = report.planTotal {
            ws.write(planTotal, row: row, col: 1, format: .cell)
        } else {
            ws.write("\u{2014}", row: row, col: 1, format: .cell)
        }
        row += 2

        // Status summary
        if !report.statusSummary.isEmpty {
            ws.write("Status", row: row, col: 0, format: .header)
            ws.write("Count", row: row, col: 1, format: .header)
            row += 1
            for item in report.statusSummary {
                ws.write(item.status, row: row, col: 0, format: .cell)
                ws.write(item.count, row: row, col: 1, format: .cell)
                row += 1
            }
            row += 1
        }

        // Plan state summary
        if let planSummary = report.planStateSummary, !planSummary.isEmpty {
            ws.write("Plan State", row: row, col: 0, format: .header)
            ws.write("Count", row: row, col: 1, format: .header)
            row += 1
            for item in planSummary {
                ws.write(item.state, row: row, col: 0, format: .cell)
                ws.write(item.count, row: row, col: 1, format: .cell)
                row += 1
            }
        }
    }

    // MARK: - Update Failures
    // Source: `jamf-cli pro report update-status --scan-failures --output json`

    func writeUpdateFailures() throws {
        let names = Self.updateFailureKinds
        guard let raw = try loadScan(names: names, accepts: Self.isUpdateScan),
              Self.isUpdateScan(raw) else {
            try failUnreadableScan("Update Failures", names: names, ncols: 8)
        }
        let ws = workbook.addSheet("Update Failures")
        let ts = ISO8601Time.string(now)
        var row = ws.writeSheetHeader(title: t("Update Failures"),
                                      subtitle: snapshotSubtitle(
                                          names: Self.updateFailureKinds,
                                          generated: ts),
                                      ncols: 8,
                                      scope: wholeFleetSheetNote(["Update Failures"]))
        ws.setColumnWidth(0, 0, 26)
        ws.setColumnWidth(1, 1, 14)
        ws.setColumnWidth(2, 2, 14)
        ws.setColumnWidth(3, 3, 14)
        ws.setColumnWidth(4, 4, 14)

        let envelope = firstDict(raw)
        let errorDevices = (envelope["error_devices"] as? [[String: Any]]) ?? []
        let failedPlans = (envelope["failed_plans"] as? [[String: Any]]) ?? []

        if !errorDevices.isEmpty {
            ws.write("Error Devices", row: row, col: 0, format: .header)
            row += 1
            let hdrs = ["Name", "Serial", "OS Version", "Status", "Product Key"]
            for (col, h) in hdrs.enumerated() { ws.write(h, row: row, col: col, format: .header) }
            row += 1
            for item in errorDevices {
                ws.write(item["name"] as? String ?? "", row: row, col: 0, format: .cell)
                ws.write(item["serial"] as? String ?? "", row: row, col: 1, format: .cell)
                ws.write(item["os_version"] as? String ?? "", row: row, col: 2, format: .cell)
                ws.write(item["status"] as? String ?? "", row: row, col: 3, format: .cell)
                ws.write(item["product_key"] as? String ?? "", row: row, col: 4, format: .cell)
                row += 1
            }
            row += 1
        }

        if !failedPlans.isEmpty {
            ws.write("Failed Plans", row: row, col: 0, format: .header)
            row += 1
            let hdrs = ["Name", "Serial", "OS Version", "State", "Action", "Version", "Error"]
            for (col, h) in hdrs.enumerated() { ws.write(h, row: row, col: col, format: .header) }
            row += 1
            for item in failedPlans {
                ws.write(item["name"] as? String ?? "", row: row, col: 0, format: .cell)
                ws.write(item["serial"] as? String ?? "", row: row, col: 1, format: .cell)
                ws.write(item["os_version"] as? String ?? "", row: row, col: 2, format: .cell)
                ws.write(item["state"] as? String ?? "", row: row, col: 3, format: .cell)
                ws.write(item["action"] as? String ?? "", row: row, col: 4, format: .cell)
                ws.write(item["version"] as? String ?? "", row: row, col: 5, format: .cell)
                ws.write(item["error"] as? String ?? "", row: row, col: 6, format: .cell)
                row += 1
            }
        }

        if errorDevices.isEmpty && failedPlans.isEmpty {
            let noData = asInt(envelope["total"]) == 0 && asInt(envelope["plan_total"]) == 0
            ws.write(noData ? Self.noUpdateDataText : "No update failures found.",
                     row: row, col: 0, format: .cell)
        }
    }

    /// The newest failure scan's tree: nil when the file is there and cannot be used (a read
    /// refused it, as for a link, or it is not JSON, or it holds `null`), which the tab says;
    /// `noCachedData` when there is no file, which leaves the tab out.
    private func loadScan(names: [String], accepts: @escaping (Any) -> Bool) throws -> Any? {
        // A link or a plain file where the scan folder should be leaves no snapshot to cache, so
        // the load below would say "no data" and leave the tab out.
        if FileManager.hasUnreadableSnapshotFolder(kinds: names, in: dataDir) { return nil }
        do {
            return try loadLatestJSON(names: names, accepts: accepts)
        } catch CoreDashboardError.noCachedData
            where newestSnapshotUnreadable(names: names) {
            return nil
        } catch let error as CoreDashboardError {
            throw error
        } catch is SnapshotHoldsNullError {
            AppLogger.collect.warning("\(names[0], privacy: .public) snapshot holds null")
            return nil
        } catch {
            AppLogger.collect.warning("\(names[0], privacy: .public) snapshot is not valid JSON")
            return nil
        }
    }

    /// Whether the Updates screen's own decoder takes the document as a `--scan-failures` scan:
    /// an envelope with a `total`, rows of every field and `error_devices` or `failed_plans`
    /// (null counts), first in a list. Anything else, a summary or a bare object included, is
    /// not a scan, so its tab does not read "No update failures found." where that screen says
    /// the scan cannot be read.
    static func isUpdateScan(_ raw: Any) -> Bool {
        guard JSONSerialization.isValidJSONObject(raw),
              let data = try? JSONSerialization.checkedData(withJSONObject: raw)
        else { return false }
        return (try? JSONDecoder().decode([UpdateFailuresReport].self, from: data))?.first != nil
    }

    /// A failure-scan tab when the scan file is there but cannot be read: the title and the
    /// sentence below, in place of rows that would read as no failures. The tab is kept and the
    /// writer then throws, so the sheet counts as failed and the run is partial, which a reader
    /// of the workbook alone would not learn.
    private func failUnreadableScan(_ name: String, names: [String], ncols: Int) throws -> Never {
        let ws = workbook.addSheet(name)
        let row = ws.writeSheetHeader(
            title: t(name),
            // No names: the file was not read, so there is no "Data as of".
            subtitle: snapshotSubtitle(names: [], generated: ISO8601Time.string(now)),
            ncols: ncols, scope: wholeFleetSheetNote([name]))
        ws.setColumnWidth(0, 0, 30)
        ws.write(Self.scanUnreadableText, row: row, col: 0, format: .cell)
        AppLogger.collect.warning(
            "\(names[0], privacy: .public) scan cannot be used; its sheet fails, the run is partial")
        throw UnreadableScanError(names: names)
    }

    static let scanUnreadableText = "The failure scan could not be read, so failures are not "
        + "listed. Collect again to refresh it."

    /// jamf-cli's "No managed software update data found." lands as a report with no
    /// statuses and no plans (`ReportEngine.emptyUpdateReport`): no figure, not 0 devices.
    static let noUpdateDataText =
        "No Managed Software Update data: Jamf Pro reported no update statuses and no plans."

    // MARK: - Inventory Summary
    // Source: `jamf-cli pro report inventory-summary --output json`
    // Shape: [{model, os_version, count}] sorted descending by count.

    func writeInventorySummary() throws {
        let raw = try loadLatestJSON(names: Self.inventorySummaryKinds)
        let ws = workbook.addSheet("Inventory Summary")
        let ts = ISO8601Time.string(now)
        var row = ws.writeSheetHeader(title: t("Inventory Summary"),
                                      subtitle: "Generated: \(ts)", ncols: 3,
                                      scope: wholeFleetSheetNote(["Inventory Summary"]))
        ws.setColumnWidth(0, 0, 36)
        ws.setColumnWidth(1, 1, 18)
        ws.setColumnWidth(2, 2, 14)

        let items = (raw as? [[String: Any]]) ?? []
        guard !items.isEmpty else { return }

        let headers = ["Model", "OS Version", "Device Count"]
        for (col, h) in headers.enumerated() { ws.write(h, row: row, col: col, format: .header) }
        row += 1

        let sorted = items.sorted {
            let a = asInt($0["count"]) ?? 0
            let b = asInt($1["count"]) ?? 0
            return a > b
        }
        for item in sorted {
            ws.write(item["model"] as? String ?? "Unknown", row: row, col: 0, format: .cell)
            ws.write(item["os_version"] as? String ?? "Unknown", row: row, col: 1, format: .cell)
            ws.writeCount(asInt(item["count"]), row: row, col: 2, format: .cell)
            row += 1
        }
    }

    // MARK: - Device Compliance
    // Source: `jamf-cli pro report device-compliance --output json`

    func writeDeviceCompliance() throws {
        let items = try loadDeviceComplianceRows()
        let ws = workbook.addSheet("Device Compliance")
        let ts = ISO8601Time.string(now)
        var row = ws.writeSheetHeader(title: t("Device Compliance"),
                                      subtitle: snapshotSubtitle(
                                          names: ["device-compliance", "device_compliance"],
                                          generated: ts, prefix: ruleDayNote ?? ""),
                                      ncols: 5, scope: scopeNoteText)
        ws.setColumnWidth(0, 0, 30)
        ws.setColumnWidth(1, 1, 16)
        ws.setColumnWidth(2, 2, 10)
        ws.setColumnWidth(3, 3, 10)
        ws.setColumnWidth(4, 4, 18)

        guard !items.isEmpty else { return }

        let headers = ["Name", "Serial", "Managed", "Stale", "Days Since Check-in"]
        for (col, h) in headers.enumerated() { ws.write(h, row: row, col: col, format: .header) }
        row += 1

        for item in items {
            let isStale = isStaleDevice(item)
            let fmt: CellFormat = isStale ? .yellow : .cell
            ws.write(item.name ?? "", row: row, col: 0, format: fmt)
            ws.write(item.serial ?? "", row: row, col: 1, format: fmt)
            ws.write(item.managed.map { $0 ? "Yes" : "No" } ?? "", row: row, col: 2, format: fmt)
            ws.write(isStale ? "Yes" : "No", row: row, col: 3, format: fmt)
            if let d = item.resolvedDaysSinceContact {
                ws.write(d, row: row, col: 4, format: fmt)
            } else {
                ws.write("", row: row, col: 4, format: fmt)
            }
            row += 1
        }
    }

    /// Typed device-compliance rows from the newest snapshot. Throws `noCachedData` when there
    /// is none and the decode error when the file is corrupt, so a corrupt cache fails the
    /// sheet ([fail]) instead of skipping it.
    private func loadAllDeviceComplianceRows() throws -> [DeviceComplianceRow] {
        let data = try loadLatestJSONData(names: Self.complianceKinds)
        let rows = try JSONDecoder().decode(
            [DeviceComplianceRow].self, from: data.nullAsEmptyList)
        AttentionLog.noteReadable(Self.complianceKinds)
        return rows
    }

    /// The rows a Mac figure counts: `loadAllDeviceComplianceRows` less the Macs the fleet scope
    /// leaves out. A sheet that skips on "no snapshot" tests the whole list, so a fleet whose
    /// Macs are all left out is a measured empty tab, not a skipped one.
    private func loadDeviceComplianceRows() throws -> [DeviceComplianceRow] {
        keptCompliance(try loadAllDeviceComplianceRows())
    }

    /// Whether a Mac is stale under the stale rule (`thresholds.stale_device_days` and
    /// `stale_basis`), the meaning of every "stale" label in the workbook. jamf-cli's own
    /// `stale` flag is a 14-day cut that the row only falls back to when it knows no date.
    private func isStaleDevice(_ row: DeviceComplianceRow) -> Bool {
        isStale(row, rule: config.staleRule)
    }

    private func isStale(_ row: DeviceComplianceRow, rule: StaleRule) -> Bool {
        let index = computerDates(for: rule)
        return row.isStale(rule.applied(computers: index), computers: index, judging: macJudging)
    }

    /// The day Mac ages are counted to: the newer of the `computers` and `device-compliance`
    /// files that hold Macs (`JudgingDate`).
    var macJudging: JudgingDate {
        macJudgingCache.value {
            JudgingDate(
                [judgingFile(Self.computersKinds), judgingFile(Self.complianceKinds)], run: run)
        }
    }

    private func judgingFile(_ names: [String]) -> JudgingDate.File {
        let url = (try? latestSnapshot(names: names))?.url
        let rows = (try? loadLatestJSON(names: names)).flatMap {
            ReportEngine.snapshotRows(object: $0, kinds: names)
        }
        return .init(
            date: url.flatMap { FileManager.snapshotDate(of: $0, now: run) },
            suppliesDevices: rows?.isEmpty == false)
    }

    /// Whether a Mac is in contact within `stale_device_days` and has a Jamf binary: the
    /// verdict the Active card and the `checked_in` score factor give (`StaleRule.isActive`).
    /// A Mac with no usable date, a date in the future or no Jamf binary is neither active nor
    /// stale.
    private func isActiveDevice(_ row: DeviceComplianceRow) -> Bool {
        isActive(row, rule: config.staleRule)
    }

    private func isActive(_ row: DeviceComplianceRow, rule: StaleRule) -> Bool {
        let index = computerDates(for: rule)
        return row.isActive(
            rule.applied(computers: index), computers: index, judging: macJudging)
    }

    /// The row for the Macs a count leaves out because they are in neither the stale nor the
    /// active group: no usable date, a date in the future or no Jamf binary.
    static let notCountedLabel = "Not counted (no usable date or no Jamf binary)"
    /// A security row's status when it is not graded; the legend under the table explains it.
    static let notCountedStatus = "Not counted"

    /// The configured stale rule as the counts above apply it: the check-in alone when the
    /// basis reads dates only `computers` has and the snapshot is missing. A subtitle names this,
    /// so it never states a basis the figures did not use.
    private var appliedStaleRule: StaleRule {
        config.staleRule.applied(computers: computerDates(for: config.staleRule))
    }

    /// The day a sheet on the stale rule names. A date only `computers` has is counted to the
    /// collect day here; jamf-cli's own day count is not counted from any day.
    private var ruleDayNote: String? {
        appliedStaleRule.needsComputers ? Self.agesCounted(macJudging) : nil
    }

    /// A sheet subtitle's parts, those that apply.
    static func subtitleText(_ parts: String?...) -> String {
        parts.compactMap { $0 }.joined(separator: " | ")
    }

    /// The dates of each Mac in `computers`, only when `rule` counts a date the
    /// device-compliance rows lack.
    private func computerDates(for rule: StaleRule) -> ComputerDateIndex? {
        guard rule.needsComputers else { return nil }
        return computerDateIndex.value {
            (try? loadLatestJSONData(names: ["computers", "computers-list", "computers_list"]))
                .flatMap(ComputerDateIndex.init)
        }
    }

    /// What a sheet's subtitle says about the rule: the window, and the dates when they are
    /// not just the check-in.
    func ruleSubtitle(_ rule: StaleRule, window: String = "Stale threshold") -> String {
        rule.usesDefaultBasis
            ? "\(window): \(rule.days) days"
            : "\(window): \(rule.days) days since \(rule.basisPhrase)"
    }

    // MARK: - Policy Health
    // Source: `jamf-cli pro report policy-status --output json`

    func writePolicyHealth() throws {
        let raw = try loadLatestJSON(names: ["policy-status", "policy_status"])
        let ws = workbook.addSheet("Policy Health")
        let ts = ISO8601Time.string(now)
        var row = ws.writeSheetHeader(title: t("Policy Health"),
                                      subtitle: "Generated: \(ts)", ncols: 6,
                                      scope: wholeFleetSheetNote(["Policy Health"]))
        ws.setColumnWidth(0, 0, 14)
        ws.setColumnWidth(1, 1, 36)
        ws.setColumnWidth(2, 2, 24)
        ws.setColumnWidth(3, 3, 14)
        ws.setColumnWidth(4, 4, 30)

        guard let items = raw as? [[String: Any]], let first = items.first else { return }

        // Summary block
        if let summary = first["summary"] as? [String: Any] {
            let fields: [(String, Int?)] = [
                ("Total Policies", asInt(summary["total_policies"])),
                ("Enabled", asInt(summary["enabled"])),
                ("Disabled", asInt(summary["disabled"])),
                ("Config Findings", asInt(summary["config_findings"])),
                ("Warnings", asInt(summary["warnings"])),
                ("Info", asInt(summary["info"])),
            ]
            ws.write("Metric", row: row, col: 0, format: .header)
            ws.write("Count", row: row, col: 1, format: .header)
            row += 1
            for (label, value) in fields {
                ws.write(label, row: row, col: 0, format: .cell)
                // Absent in the snapshot is not 0.
                if let value { ws.write(value, row: row, col: 1, format: .cell) }
                else { ws.write("\u{2014}", row: row, col: 1, format: .cell) }
                row += 1
            }
            row += 1
        }

        // Config findings
        let findings = (first["config_findings"] as? [[String: Any]]) ?? []
        if !findings.isEmpty {
            ws.write("Config Findings", row: row, col: 0, format: .header)
            row += 1
            let hdrs = ["Severity", "Policy", "Check", "Detail"]
            for (col, h) in hdrs.enumerated() { ws.write(h, row: row, col: col, format: .header) }
            row += 1
            for finding in findings {
                let severity = finding["severity"] as? String ?? ""
                let fmt: CellFormat = severity.lowercased() == "error" ? .red : .yellow
                ws.write(severity, row: row, col: 0, format: fmt)
                ws.write(finding["policy"] as? String ?? "", row: row, col: 1, format: .cell)
                ws.write(finding["check"] as? String ?? "", row: row, col: 2, format: .cell)
                ws.write(finding["detail"] as? String ?? "", row: row, col: 3, format: .cell)
                row += 1
            }
        }
    }

    // MARK: - Profile Status
    // Source: `jamf-cli pro report profile-status --output json`, one envelope
    // `[{summary, failures, device_failures, device_pending}]`. `failures` lists each profile
    // that errored in the report window; `classic-macos-profiles` only has {id, name}.

    func writeProfileStatus() throws {
        let names = ["profile-status", "profile_status"]
        guard let report = try loadFailureReport(names: names, uniqueKey: "unique_profiles") else {
            throw CoreDashboardError.noCachedData(names: ["profile-status"])
        }
        let ws = workbook.addSheet("Profile Status")
        let ts = ISO8601Time.string(now)
        writeFailureReport(
            ws, report, title: "Profile Status", subject: "Profiles",
            subtitle: snapshotSubtitle(names: names, generated: ts),
            warnAtErrors: config.thresholds?.resolvedProfileErrorWarning ?? 10)
    }

    // MARK: - App Status
    // Source: `jamf-cli pro report app-status --output json`, the same envelope as
    // profile-status with `unique_apps` in the summary.

    func writeAppStatus() throws {
        let names = ["app-status", "app_status"]
        guard let report = try loadFailureReport(names: names, uniqueKey: "unique_apps") else {
            throw CoreDashboardError.noCachedData(names: ["app-status"])
        }
        let ws = workbook.addSheet("App Status")
        let ts = ISO8601Time.string(now)
        writeFailureReport(
            ws, report, title: "App Status", subject: "Apps",
            subtitle: snapshotSubtitle(names: names, generated: ts), warnAtErrors: 1)
    }

    /// What `profile-status` and `app-status` carry: the window, the totals and one row per
    /// profile or app that errored.
    private struct FailureReport {
        let days: Int?
        let totalErrors: Int?
        let uniqueItems: Int
        let uniqueDevices: Int?
        let failures: [[String: Any]]
    }

    /// Reads the newest snapshot of `names` as a `FailureReport`. Throws `noCachedData` when
    /// there is none and the parse error when the file is corrupt; nil when it is valid JSON
    /// that is not the `{summary, failures}` envelope.
    private func loadFailureReport(names: [String], uniqueKey: String) throws -> FailureReport? {
        let raw = try loadLatestJSON(names: names)
        guard let envelope = (raw as? [[String: Any]])?.first,
              envelope["summary"] != nil || envelope["failures"] != nil else { return nil }
        let summary = envelope["summary"] as? [String: Any] ?? [:]
        let failures = (envelope["failures"] as? [[String: Any]]) ?? []
        return FailureReport(
            days: asInt(summary["days"]),
            totalErrors: asInt(summary["total_errors"]),
            uniqueItems: asInt(summary[uniqueKey]) ?? failures.count,
            uniqueDevices: asInt(summary["unique_devices"]),
            failures: failures)
    }

    /// Summary rows, then one table row per failing profile or app, most errors first. An
    /// errors cell turns yellow at `warnAtErrors` or more.
    private func writeFailureReport(
        _ ws: Worksheet, _ report: FailureReport,
        title: String, subject: String, subtitle: String, warnAtErrors: Int
    ) {
        var row = ws.writeSheetHeader(title: t(title), subtitle: subtitle, ncols: 7)
        for (col, width) in [8.0, 36, 14, 10, 10, 14, 60].enumerated() {
            ws.setColumnWidth(col, col, width)
        }
        let window = report.days.map { "last \($0) days" } ?? "report window"
        let summary: [(String, Int?)] = [
            ("\(subject) with errors", report.uniqueItems),
            ("Devices affected", report.uniqueDevices),
            ("Total errors", report.totalErrors),
        ]
        ws.write("Install errors, \(window)", row: row, col: 0, format: .header)
        ws.write("", row: row, col: 1, format: .header)
        row += 1
        for (label, value) in summary {
            ws.write(label, row: row, col: 0, format: .cell)
            ws.writeCount(value, row: row, col: 1, format: .cell)
            row += 1
        }
        row += 1
        guard !report.failures.isEmpty else {
            ws.write("No \(subject.lowercased()) reported install errors.",
                     row: row, col: 0, format: .cell)
            return
        }

        let hdrs = ["ID", "Name", "Device Type", "Errors", "Devices", "Last Error", "Top Error"]
        for (col, h) in hdrs.enumerated() { ws.write(h, row: row, col: col, format: .header) }
        row += 1
        let ordered = report.failures.sorted {
            (asInt($0["errors"]) ?? 0) > (asInt($1["errors"]) ?? 0)
        }
        for item in ordered {
            let errors = asInt(item["errors"])
            let id = item["id"] as? String ?? asInt(item["id"]).map(String.init) ?? ""
            ws.write(id, row: row, col: 0, format: .cell)
            ws.write(FailureRowName.display(name: item["name"] as? String, id: id.isEmpty ? nil : id,
                                            noun: subject == "Apps" ? "app" : "profile"),
                     row: row, col: 1, format: .cell)
            ws.write(item["device_type"] as? String ?? "", row: row, col: 2, format: .cell)
            ws.writeCount(errors, row: row, col: 3,
                         format: (errors ?? 0) >= warnAtErrors ? .yellow : .cell)
            ws.writeCount(asInt(item["devices"]), row: row, col: 4, format: .cell)
            ws.write(item["last_error"] as? String ?? "", row: row, col: 5, format: .cell)
            ws.write(item["top_error"] as? String ?? "", row: row, col: 6, format: .cell)
            row += 1
        }
    }

    // MARK: - Software Installs
    // Source: `jamf-cli pro report software-installs --output json`

    func writeSoftwareInstalls() throws {
        let raw = try loadLatestJSON(names: ["software-installs", "software_installs"])
        let ws = workbook.addSheet("Software Installs")
        let ts = ISO8601Time.string(now)
        var row = ws.writeSheetHeader(title: t("Software Installs"),
                                      subtitle: "Generated: \(ts)", ncols: 3)
        ws.setColumnWidth(0, 0, 40)
        ws.setColumnWidth(1, 1, 20)
        ws.setColumnWidth(2, 2, 10)

        let items = (raw as? [[String: Any]]) ?? []
        guard !items.isEmpty else { return }

        let hdrs = ["Name", "Version", "Count"]
        for (col, h) in hdrs.enumerated() { ws.write(h, row: row, col: col, format: .header) }
        row += 1

        // jamf-cli's rows: `title`, `version`, `device_count`. A missing count stays blank.
        for item in items {
            ws.write(item["title"] as? String ?? "", row: row, col: 0, format: .cell)
            ws.write(item["version"] as? String ?? "", row: row, col: 1, format: .cell)
            ws.write(asInt(item["device_count"]), row: row, col: 2, format: .cell)
            row += 1
        }
    }

    // MARK: - EA Definitions
    // Source: `jamf-cli pro computer-extension-attributes list --output json`

    func writeEADefinitions() throws {
        let raw = try loadLatestJSON(names: ["computer-extension-attributes", "ea-definitions"])
        let ws = workbook.addSheet("EA Definitions")
        let ts = ISO8601Time.string(now)
        var row = ws.writeSheetHeader(title: t("EA Definitions"),
                                      subtitle: "Generated: \(ts)", ncols: 4)
        ws.setColumnWidth(0, 0, 8)
        ws.setColumnWidth(1, 1, 36)
        ws.setColumnWidth(2, 2, 14)
        ws.setColumnWidth(3, 3, 40)

        let items = (raw as? [[String: Any]]) ?? []
        guard !items.isEmpty else { return }

        let hdrs = ["ID", "Name", "Data Type", "Description"]
        for (col, h) in hdrs.enumerated() { ws.write(h, row: row, col: col, format: .header) }
        row += 1

        for item in items {
            ws.write(item["id"] as? String ?? "", row: row, col: 0, format: .cell)
            ws.write(item["name"] as? String ?? "", row: row, col: 1, format: .cell)
            // jamf-cli writes `dataType`; `data_type` is the legacy `ea-definitions` spelling.
            let dataType = item["dataType"] as? String ?? item["data_type"] as? String
            ws.write(ExtensionAttribute.dataTypeLabel(dataType), row: row, col: 2, format: .cell)
            ws.write(item["description"] as? String ?? "", row: row, col: 3, format: .cell)
            row += 1
        }
    }

    // MARK: - EA Coverage
    // Source: `jamf-cli pro report ea-results --all --output json`

    func writeEACoverage() throws {
        let names = ["ea-results", "ea_results"]
        guard let items = try loadEAResultRows(names: names)
        else { throw CoreDashboardError.noCachedData(names: names) }
        let ws = workbook.addSheet("EA Coverage")
        let ts = ISO8601Time.string(now)
        var row = ws.writeSheetHeader(title: t("EA Coverage"),
                                      subtitle: BoundedFile.withPartialNote(
                                          "Generated: \(ts)", kind: "ea-results"), ncols: 5,
                                      scope: wholeFleetSheetNote(["EA Coverage"]))
        ws.setColumnWidth(0, 0, 28)
        ws.setColumnWidth(1, 1, 20)
        ws.setColumnWidth(2, 2, 16)
        ws.setColumnWidth(3, 3, 12)
        ws.setColumnWidth(4, 4, 20)

        guard !items.isEmpty else { return }
        // jamf-cli's rows name the Mac (`device`) and carry no serial: it comes from the
        // `computers` snapshot, only for a name one Mac has.
        let serials = (try? loadLatestJSONData(names: ["computers"]))
            .map(EASheets.serialsByName) ?? [:]

        let hdrs = ["EA Name", "Computer", "Serial", "Value"]
        for (col, h) in hdrs.enumerated() { ws.write(h, row: row, col: col, format: .header) }
        row += 1

        for item in items {
            let device = (item.device ?? item.computerName ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            ws.write(item.eaName ?? "", row: row, col: 0, format: .cell)
            ws.write(device, row: row, col: 1, format: .cell)
            ws.write(item.serial ?? serials[EASheets.key(device)] ?? "",
                     row: row, col: 2, format: .cell)
            ws.write(item.value?.stringValue ?? "", row: row, col: 3, format: .cell)
            row += 1
        }
    }

    // MARK: - Mobile Fleet Summary
    // Sources: overview + mobile-devices-list (or a legacy mobile-device-inventory-details)
    // + classic-ios-profiles

    func writeMobileFleetSummary() throws {
        let everyMobileRow = normalizeMobileInventory()
        let (mobileRows, mobileLeftOut) = keptMobile(everyMobileRow)
        let profileRows = normalizeMobileProfiles()
        guard !everyMobileRow.isEmpty || !profileRows.isEmpty else {
            throw noMobileRows(sheet: "Mobile Fleet Summary")
        }

        let ws = workbook.addSheet("Mobile Fleet Summary")
        let ts = ISO8601Time.string(now)
        // Profiles alone write this sheet too, with no device to age.
        let counted = everyMobileRow.isEmpty ? nil : Self.agesCounted(mobileJudging)
        var row = ws.writeSheetHeader(title: t("Mobile Fleet Summary"),
                                      subtitle: Self.subtitleText(counted, "Generated: \(ts)"),
                                      ncols: 3, scope: scopeNoteText)
        ws.setColumnWidth(0, 0, 30)
        ws.setColumnWidth(1, 1, 20)
        ws.setColumnWidth(2, 2, 20)

        let staleThreshold = config.thresholds?.resolvedStaleDays ?? 30
        let summary = summarizeMobileInventory(mobileRows, staleDays: staleThreshold)

        var summaryPairs: [(String, Any)] = []
        if !everyMobileRow.isEmpty {
            summaryPairs += [
                ("Inventory Rows Returned", summary.total),
                ("Managed Rows", countCell(summary.managed)),
                fleetScope.excludesUnmanaged
                    ? ("Unmanaged Rows Left Out", countCell(mobileLeftOut))
                    : ("Unmanaged Rows", countCell(summary.unmanaged)),
                ("Supervised Devices", countCell(summary.supervised)),
                ("Shared iPad Devices", countCell(summary.sharedIPad)),
                ("Assigned Users", summary.assigned),
                ("Activation Lock Enabled", countCell(summary.activationLock)),
                ("Passcode Compliant", countCell(summary.passcodeCompliant)),
                ("Inventory Older Than \(staleThreshold) Days", countCell(summary.stale)),
            ]
            if summary.managed != nil, summary.managementUnknown > 0 {
                summaryPairs.insert(("Management State Unknown", summary.managementUnknown), at: 3)
            }
        }
        if everyMobileRow.isEmpty, mobileListUnreadable(
            sheet: "Mobile Fleet Summary", outcome: "its device figures are left out") {
            summaryPairs.append(("Mobile Device List", "List could not be read"))
        }
        if !profileRows.isEmpty {
            summaryPairs.append(("Mobile Config Profiles (List)", profileRows.count))
        }

        for (label, value) in summaryPairs {
            ws.write(label, row: row, col: 0, format: .cell)
            if let i = value as? Int {
                ws.write(i, row: row, col: 1, format: .cell)
            } else {
                ws.write("\(value)", row: row, col: 1, format: .cell)
            }
            row += 1
        }

        if !mobileRows.isEmpty {
            row = writeCounterBlock(ws: ws, row: row,
                                    title: "Device Family Distribution",
                                    colHeader: "Device Family",
                                    counts: summary.families)
            row = writeCounterBlock(ws: ws, row: row,
                                    title: "OS Version Distribution",
                                    colHeader: "OS Version",
                                    counts: summary.osVersions)
            writeCounterBlock(ws: ws, row: row,
                              title: "Top Models", colHeader: "Model",
                              counts: summary.models, maxRows: 10)
        }
    }

    // MARK: - Hardware Models
    // Source: inventory-summary [{model, os_version, count}], aggregated by model.

    func writeHardwareModels() throws {
        let raw = try loadLatestJSON(names: Self.inventorySummaryKinds)
        let items = (raw as? [[String: Any]]) ?? []
        guard !items.isEmpty else {
            throw CoreDashboardError.noCachedData(names: ["inventory-summary"])
        }

        // Nil once a row of the model has no count: a sum without it would claim too few.
        var modelCounts: [String: Int?] = [:]
        for item in items {
            let model = (item["model"] as? String ?? "Unknown").trimmingCharacters(in: .whitespaces)
            let count = asCountToAdd(item["count"])
            let sum: Int? = modelCounts[model, default: 0].flatMap { known in
                count.map { known + $0 }
            }
            // Not by subscript, where nil would take the model out.
            modelCounts.updateValue(sum, forKey: model)
        }
        let computerRows = modelCounts
            .map { (model: $0.key, count: $0.value) }
            // An unread count may be a large one: first, so that the cut below never takes it.
            .sorted { ($1.count ?? .max, $0.model) < ($0.count ?? .max, $1.model) }

        let ws = workbook.addSheet("Hardware Models")
        let ts = ISO8601Time.string(now)
        var row = ws.writeSheetHeader(title: t("Hardware Models"),
                                      subtitle: "Generated: \(ts)", ncols: 2,
                                      scope: wholeFleetSheetNote(["Hardware Models"]))
        ws.setColumnWidth(0, 0, 40)
        ws.setColumnWidth(1, 1, 14)

        ws.write("Computer Models", row: row, col: 0, format: .header)
        ws.write("Count", row: row, col: 1, format: .header)
        row += 1
        for item in computerRows.prefix(20) {
            ws.write(item.model, row: row, col: 0, format: .cell)
            ws.writeCount(item.count, row: row, col: 1, format: .cell)
            row += 1
        }
    }

    // MARK: - Mobile Inventory
    // Source: mobile-devices-list (or a newer legacy mobile-device-inventory-details)

    func writeMobileInventory() throws {
        let everyRow = normalizeMobileInventory()
        guard !everyRow.isEmpty else { throw noMobileRows(sheet: "Mobile Inventory") }
        let (rows, leftOut) = keptMobile(everyRow)

        let staleThreshold = config.thresholds?.resolvedStaleDays ?? 30
        let summary = summarizeMobileInventory(rows, staleDays: staleThreshold)

        let ws = workbook.addSheet("Mobile Inventory")
        let ts = ISO8601Time.string(now)
        var row = ws.writeSheetHeader(title: t("Mobile Inventory"),
                                      subtitle: Self.subtitleText(
                                          Self.agesCounted(mobileJudging), "Generated: \(ts)"),
                                      ncols: 20, scope: scopeNoteText)

        var summaryPairs: [(String, Any)] = [
            ("Total Mobile Devices", summary.total),
            ("Managed", countCell(summary.managed)),
            fleetScope.excludesUnmanaged
                ? ("Unmanaged Left Out", countCell(leftOut))
                : ("Unmanaged", countCell(summary.unmanaged)),
            ("Supervised", countCell(summary.supervised)),
            ("Shared iPad", countCell(summary.sharedIPad)),
            ("Assigned Users", summary.assigned),
            ("Inventory Older Than Threshold", countCell(summary.stale)),
        ]
        if summary.managed != nil, summary.managementUnknown > 0 {
            summaryPairs.insert(("Management State Unknown", summary.managementUnknown), at: 3)
        }
        for (label, value) in summaryPairs {
            ws.write(label, row: row, col: 0, format: .cell)
            ws.write(value, row: row, col: 1, format: .cell)
            row += 1
        }
        row += 1

        let headers: [String] = [
            "Jamf Pro ID", "Device Name", "Serial Number", "Device Family",
            "Managed", "Supervised", "Shared iPad", "Model", "OS Version",
            "Username", "Email", "Department", "Building",
            "Last Inventory Update", "Days Since Inventory",
            "Activation Lock", "Passcode Compliant", "Data Protection",
            "Jailbreak Status", "Ownership",
        ]
        let widths: [Double] = [12, 26, 18, 14, 11, 11, 11, 24, 12, 18, 24, 18, 18, 22, 18, 16, 18, 18, 18, 14]
        for (col, width) in widths.enumerated() { ws.setColumnWidth(col, col, width) }
        for (col, h) in headers.enumerated() { ws.write(h, row: row, col: col, format: .header) }
        row += 1

        let sorted = rows.sorted {
            let fa = $0["Device Family"] as? String ?? ""
            let fb = $1["Device Family"] as? String ?? ""
            if fa != fb { return fa < fb }
            let na = $0["Device Name"] as? String ?? ""
            let nb = $1["Device Name"] as? String ?? ""
            if na != nb { return na < nb }
            return ($0["Serial Number"] as? String ?? "") < ($1["Serial Number"] as? String ?? "")
        }
        for item in sorted {
            for (col, header) in headers.enumerated() {
                let value = item[header] ?? ""
                if header == "Days Since Inventory", let days = value as? Int {
                    let fmt: CellFormat = days > staleThreshold * 2 ? .red
                        : days > staleThreshold ? .yellow : .cell
                    ws.write(days, row: row, col: col, format: fmt)
                } else if let s = value as? String {
                    ws.write(s, row: row, col: col, format: .cell)
                } else if let i = value as? Int {
                    ws.write(i, row: row, col: col, format: .cell)
                } else {
                    ws.write("", row: row, col: col, format: .cell)
                }
            }
            row += 1
        }
    }

    // MARK: - Audit Summary
    // Source: `jamf-cli pro audit --output json`

    /// The Platform checks' rows for the Audit Summary tab, read as the HTML report reads them
    /// (`ReportEngine.recordRows`: a list, or the `results` of an envelope). No snapshot of them
    /// is `rows == nil` and the tab's note. One that is there and cannot be read (`null`,
    /// truncated, refused by the loader, not a list of records) is the same note, with a
    /// non-skippable error kept for the tab to throw once it is written, so the run is partial.
    private func platformAuditRead() -> (rows: [[String: Any]]?, unreadable: Error?) {
        guard includesPlatformAudit else { return (nil, nil) }
        let names = [ReportEngine.platformAuditKind]
        // A link or a plain file where the folder should be, with no snapshot to pick elsewhere,
        // is a read that failed, not a kind never collected.
        if FileManager.hasUnreadableSnapshotFolder(kinds: names, in: dataDir) {
            return (nil, UnreadableScanError(names: names))
        }
        do {
            guard let rows = ReportEngine.recordRows(of: try loadLatestJSON(names: names)) else {
                return (nil, UnreadableScanError(names: names))
            }
            return (rows, nil)
        } catch let error as SnapshotHoldsNullError {
            return (nil, error)
        } catch is SheetSkippable {
            return (nil, newestSnapshotUnreadable(names: names)
                ? UnreadableScanError(names: names) : nil)
        } catch {
            return (nil, UnreadableScanError(names: names))
        }
    }

    /// The main audit's rows for the Audit Summary tab. `rows == nil` with an error is a newest
    /// audit that is there and cannot be used (refused, `null`, truncated, not a list of records,
    /// or a link where its folder should be): the tab says so and then throws it. `absent` is an
    /// audit never collected, which is not a failure.
    private func mainAuditRead()
        -> (rows: [[String: Any]]?, unreadable: Error?, absent: SheetSkippable?) {
        let names = ["audit"]
        if FileManager.hasUnreadableSnapshotFolder(kinds: names, in: dataDir) {
            return (nil, UnreadableScanError(names: names), nil)
        }
        do {
            let tree = try loadLatestJSON(names: names) { $0 is [[String: Any]] }
            guard let rows = tree as? [[String: Any]] else {
                return (nil, UnreadableScanError(names: names), nil)
            }
            return (rows, nil, nil)
        } catch let skip as SheetSkippable {
            // A newest audit the loader refused is there, not absent.
            return newestSnapshotUnreadable(names: names)
                ? (nil, UnreadableScanError(names: names), nil) : (nil, nil, skip)
        } catch let held as SnapshotHoldsNullError {
            return (nil, held, nil)
        } catch {
            // Whatever else stopped the read (a cut-off file), the tab says it was not read.
            return (nil, UnreadableScanError(names: names), nil)
        }
    }

    func writeAuditSummary() throws {
        let main = mainAuditRead()
        let (platform, platformUnreadable) = platformAuditRead()
        // Nothing collected and nothing the Platform checks say is the quiet skip; a damaged
        // Platform file is said even with no main audit beside it.
        if let absent = main.absent, platformUnreadable == nil { throw absent }
        let auditRows = main.rows
        let items = AuditRows.merged(auditRows ?? [], platform: platform ?? [])

        let ws = workbook.addSheet("Audit Summary")
        let ts = ISO8601Time.string(now)
        var row = ws.writeSheetHeader(title: t("Health Audit Summary"),
                                      subtitle: "Generated: \(ts)", ncols: 5)
        ws.setColumnWidth(0, 0, 35)
        ws.setColumnWidth(1, 1, 15)
        ws.setColumnWidth(2, 2, 15)
        ws.setColumnWidth(3, 3, 50)
        ws.setColumnWidth(4, 4, 15)

        let headers = ["Finding", "Category", "Severity", "Recommendation", "Affected"]
        for (col, h) in headers.enumerated() { ws.write(h, row: row, col: col, format: .header) }
        row += 1

        for item in items {
            let severity = (item["severity"] as? String ?? "").uppercased()
            let fmt: CellFormat = severity == "CRITICAL" ? .red
                : severity == "WARNING" ? .yellow : .cell
            ws.write(AuditFinding.label(forAuditName: item["name"] as? String ?? ""),
                     row: row, col: 0, format: fmt)
            ws.write(item["category"] as? String ?? "", row: row, col: 1, format: fmt)
            ws.write(severity, row: row, col: 2, format: fmt)
            ws.write(item["recommendation"] as? String ?? "", row: row, col: 3, format: fmt)
            ws.writeCount(asInt(item["affected"]), row: row, col: 4, format: fmt)
            row += 1
        }
        if main.unreadable != nil {
            ws.write(AuditRows.auditNotReadNote, row: row + 1, col: 0, format: .cell)
            row += 2
        }
        if includesPlatformAudit {
            if platform == nil {
                ws.write(AuditRows.platformNotReadNote, row: row + 1, col: 0, format: .cell)
            } else if let stamp = AuditRows.platformStamp(
                dataDir: dataDir,
                snapshot: latestSnapshotDate(names: [ReportEngine.platformAuditKind])) {
                ws.write(stamp.note, row: row + 1, col: 0, format: .cell)
            }
        }
        if let unreadable = main.unreadable { throw unreadable }
        if let platformUnreadable { throw platformUnreadable }
    }

    // MARK: - Group Hygiene
    // Source: `jamf-cli pro groups list --output json`
    // Shape: [{groupPlatformId, groupJamfProId, groupName, groupType, membershipCount, smart}]

    func writeGroupHygiene() throws {
        let raw = try loadLatestJSON(names: ["groups"])
        let items = (raw as? [[String: Any]]) ?? []
        guard !items.isEmpty else {
            throw CoreDashboardError.noCachedData(names: ["groups"])
        }

        let ws = workbook.addSheet("Group Hygiene")
        let ts = ISO8601Time.string(now)
        var row = ws.writeSheetHeader(title: t("Group Hygiene: Unused Groups"),
                                      subtitle: "Generated: \(ts)", ncols: 4,
                                      scope: wholeFleetSheetNote(["Group Hygiene: Unused Groups"]))
        ws.setColumnWidth(0, 0, 45)
        ws.setColumnWidth(1, 1, 15)
        ws.setColumnWidth(2, 2, 15)
        ws.setColumnWidth(3, 3, 15)

        let headers = ["Group Name", "Type", "Jamf ID", "Members"]
        for (col, h) in headers.enumerated() { ws.write(h, row: row, col: col, format: .header) }
        row += 1

        let unused = items.filter { asInt($0["membershipCount"]) == 0 }
        if unused.isEmpty {
            ws.write("No unused computer groups found.", row: row, col: 0, format: .cell)
            return
        }

        let sorted = unused.sorted {
            ($0["groupName"] as? String ?? "").lowercased() <
            ($1["groupName"] as? String ?? "").lowercased()
        }
        for item in sorted {
            ws.write(item["groupName"] as? String ?? "", row: row, col: 0, format: .cell)
            ws.write(item["groupType"] as? String ?? "", row: row, col: 1, format: .cell)
            ws.write(item["groupJamfProId"] as? String ?? "", row: row, col: 2, format: .cell)
            ws.writeCount(asInt(item["membershipCount"]), row: row, col: 3, format: .cell)
            row += 1
        }
    }

    // MARK: - Check-in Health
    // Source: device-compliance rows (fallback path; no native checkin-status in fixtures).

    func writeCheckinHealth() throws {
        guard let all = loadLatestTyped(
                names: Self.complianceKinds, as: [DeviceComplianceRow].self), !all.isEmpty else {
            throw CoreDashboardError.noCachedData(names: ["device-compliance"])
        }
        let items = keptCompliance(all)

        let threshold = config.thresholds?.resolvedCheckinOverdueDays ?? 7
        // The overdue window is its own threshold, counted over the dates `stale_basis` lists.
        let overdueRule = config.staleRule.with(days: threshold)
        let appliedOverdueRule = overdueRule.applied(computers: computerDates(for: overdueRule))
        let ws = workbook.addSheet("Check-in Health")
        let ts = ISO8601Time.string(now)
        let judging = macJudging
        var counted = Self.agesCounted(judging)
        // jamf-cli's day counts are as of the compliance file, which can be older.
        if judging.isDated, let compliance = managementComplianceDate(),
           Calendar.current.compare(compliance, to: judging.day, toGranularity: .day)
               == .orderedAscending {
            counted += " | Check-in counts from \(Self.dayText(compliance))"
        }
        var row = ws.writeSheetHeader(
            title: t("Check-in Health"),
            subtitle: "\(ruleSubtitle(appliedOverdueRule, window: "Threshold")) | \(counted) "
                + "| Generated: \(ts)",
            ncols: 6, scope: scopeNoteText)
        ws.setColumnWidth(0, 0, 30)
        ws.setColumnWidth(1, 1, 18)
        ws.setColumnWidth(2, 2, 18)
        ws.setColumnWidth(3, 3, 18)
        ws.setColumnWidth(4, 4, 18)
        ws.setColumnWidth(5, 5, 26)

        let total = items.count
        // "Overdue (>N days)": a Mac at exactly N days is still current. A row with no date
        // falls back to jamf-cli's own `stale` flag, as this sheet did for every row
        // before `checkin_overdue_days` was read.
        let overdue = items.filter { isStale($0, rule: overdueRule) }.count
        // In contact, not "not overdue": a Mac with no usable date or no Jamf binary is neither.
        let current = items.filter { isActive($0, rule: overdueRule) }.count
        let uncounted = total - current - overdue
        let pctCurrent = total > 0 ? Double(current) / Double(total) * 100 : 0.0
        let pctOverdue = total > 0 ? Double(overdue) / Double(total) * 100 : 0.0

        ws.write("Computers", row: row, col: 0, format: .header)
        ws.write("Count", row: row, col: 1, format: .header)
        ws.write("% of Total", row: row, col: 2, format: .header)
        row += 1
        ws.write("Total Computers", row: row, col: 0, format: .cell)
        ws.write(total, row: row, col: 1, format: .cell)
        ws.write("", row: row, col: 2, format: .cell)
        row += 1
        ws.write("Checked In (within \(threshold) days)", row: row, col: 0, format: .cell)
        ws.write(current, row: row, col: 1, format: .cell)
        ws.write(config.percentFormat.text(pctCurrent), row: row, col: 2, format: .cell)
        row += 1
        let overdueFmt: CellFormat = overdue > 0 ? .red : .cell
        ws.write("Overdue (>\(threshold) days)", row: row, col: 0, format: overdueFmt)
        ws.write(overdue, row: row, col: 1, format: overdueFmt)
        ws.write(config.percentFormat.text(pctOverdue), row: row, col: 2, format: overdueFmt)
        if uncounted > 0 {
            row += 1
            ws.write(Self.notCountedLabel, row: row, col: 0, format: .cell)
            ws.write(uncounted, row: row, col: 1, format: .cell)
            let share = total > 0 ? Double(uncounted) / Double(total) * 100 : 0.0
            ws.write(config.percentFormat.text(share), row: row, col: 2, format: .cell)
        }
        row += 2
        writeContactDetail(ws: ws, row: row, overdueRule: overdueRule)
    }

    /// The Macs that are overdue or that MDM reaches while their check-in or inventory lags
    /// (`ContactGap`), each with its three dates, read from the `computers` snapshot. Nothing
    /// is written without one, or when no Mac qualifies.
    private func writeContactDetail(ws: Worksheet, row startRow: Int, overdueRule: StaleRule) {
        guard let raw = try? loadLatestJSON(
                names: ["computers", "computers-list", "computers_list"]),
              let computers = raw as? [[String: Any]] else { return }
        let gapDays = config.contactGapDays
        let (now, judging) = (self.now, macJudging)
        let (scope, keys) = (macScope, macKeys)
        // Each Mac's dates and Jamf-binary state as the Management Health card and the HTML
        // report's follow-up list read them: a check-in only `device-compliance` carries keeps a
        // Mac off "Jamf binary missing". The Management Health tab has said any left-out rows.
        let found = ManagementReport.Interventions(
            merged: ManagementReport.merged(
                computers: computers, compliance: managementCompliance(),
                complianceDate: managementComplianceDate(), now: now, onLine: nil),
            health: nil)
        struct Entry {
            let name: String
            let serial: String
            let dates: ComputerDates
            let gap: ContactGap?
            let age: StaleAge?
            /// Unmanaged and never checked in (`BinaryMissing`): listed with that reason, never
            /// as a contact gap.
            let binaryMissing: Bool
        }
        // One row per Mac, as the HTML list has it: two rows of a Mac read the same merged
        // dates, so they would list it twice.
        // The row that checked in last stays, aged from the row's own dates as the HTML list does:
        // the rows of one Mac share the merged dates, which would tie them and keep the first.
        let onePerMac = found.onePerMac(computers) { item in
            let own = ComputerDates(item: item)
            return overdueRule.age(
                of: StaleInputs(
                    checkInDays: nil, checkIn: own.checkIn, inventory: own.inventory,
                    contact: own.contact, carriesDates: true),
                judging: judging)
        }.map(\.item)
        let entries: [Entry] = onePerMac.compactMap { item in
            let facts = found.facts(of: item)
            let dates = facts.dates
            let inputs = StaleInputs(
                checkInDays: facts.checkInDays, checkIn: dates.checkIn,
                inventory: dates.inventory, contact: dates.contact, carriesDates: true)
            let age = overdueRule.age(of: inputs, judging: judging)
            let binaryMissing = facts.binaryMissing
            // A Mac with no Jamf binary is unmanaged by definition and stays: that finding is
            // not a figure the scope counts. Any other left-out Mac is out of the list.
            if !binaryMissing,
               !scope.keeps(jamfID: dates.jamfID, serial: dates.serial, keys: keys).isKept {
                return nil
            }
            let gap = binaryMissing ? nil : ContactGap.of(
                checkIn: dates.checkIn, checkInDays: facts.checkInDays,
                checkInDaysAsOf: facts.checkInDaysAsOf, inventory: dates.inventory,
                contact: dates.contact, staleDays: config.staleRule.days, gapDays: gapDays,
                now: judging.day)
            let overdue = age.map { $0 > .days(overdueRule.days) } ?? false
            guard gap != nil || overdue || binaryMissing else { return nil }
            let general = item["general"] as? [String: Any]
            let hardware = item["hardware"] as? [String: Any]
            return Entry(name: general?["name"] as? String ?? item["name"] as? String ?? "",
                         serial: hardware?["serialNumber"] as? String ?? "",
                         dates: dates, gap: gap, age: age, binaryMissing: binaryMissing)
        }.sorted { lhs, rhs in
            if (lhs.gap != nil) != (rhs.gap != nil) { return lhs.gap != nil }
            return (lhs.age ?? .days(0)) > (rhs.age ?? .days(0))
        }
        guard !entries.isEmpty else { return }
        var row = startRow
        let headers = ["Name", "Serial", "Last Contact", "Last Check-in", "Last Inventory",
                       "Reason"]
        for (col, header) in headers.enumerated() {
            ws.write(header, row: row, col: col, format: .header)
        }
        row += 1
        for entry in entries {
            let fmt: CellFormat = entry.gap != nil || entry.binaryMissing ? .yellow : .cell
            let cells = [entry.name, entry.serial, Self.dayText(entry.dates.contact),
                         Self.dayText(entry.dates.checkIn), Self.dayText(entry.dates.inventory),
                         entry.gap?.label ?? (entry.binaryMissing ? BinaryMissing.shortLabel : "")]
            for (col, cell) in cells.enumerated() {
                ws.write(cell, row: row, col: col, format: fmt)
            }
            row += 1
        }
    }

    /// What a subtitle says about the day its ages are counted to.
    static func agesCounted(_ judging: JudgingDate) -> String {
        judging.isDated ? "Ages counted to \(dayText(judging.day))"
            : "Ages: collect date unknown, counted to the report's date"
    }

    /// A date as `yyyy-MM-dd`, empty when the Mac has none.
    static func dayText(_ date: Date?) -> String {
        guard let date else { return "" }
        return localDayFormatter.string(from: date)
    }

    // Local zone, built once: `dayText` runs per Mac. `.autoupdatingCurrent` follows zone changes.
    private static let localDayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .autoupdatingCurrent
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    // MARK: - Environment Stats
    // Source: `jamf-cli pro report env-stats --output json`
    // Shape: {policies: N, config_profiles: N, scripts: N, ...}

    /// The counts the tab shows; an object holding none of them is not a reading.
    private static let environmentStatsFields: [(String, String)] = [
        ("policies", "Policies"),
        ("config_profiles", "Configuration Profiles"),
        ("scripts", "Scripts"),
        ("packages", "Packages"),
        ("smart_groups_computer", "Smart Groups — Computer"),
        ("smart_groups_mobile", "Smart Groups — Mobile"),
        ("extension_attributes", "Extension Attributes"),
        ("categories", "Categories"),
    ]

    func writeEnvironmentStats() throws {
        let raw = try loadLatestJSON(names: ["env-stats", "env_stats"]) { value in
            Self.environmentStatsFields.contains {
                (value as? [String: Any])?[$0.0].flatMap(asInt) != nil
            }
        }
        let envelope = raw as? [String: Any] ?? [:]
        let rows = Self.environmentStatsFields.compactMap { key, label -> (String, Int?)? in
            guard let v = envelope[key] else { return nil }
            return (label, asInt(v))
        }
        guard !rows.isEmpty else {
            throw CoreDashboardError.noCachedData(names: ["env-stats"])
        }

        let ws = workbook.addSheet("Environment Stats")
        let ts = ISO8601Time.string(now)
        var row = ws.writeSheetHeader(title: t("Environment Stats"),
                                      subtitle: "Generated: \(ts)", ncols: 2)
        ws.setColumnWidth(0, 0, 36)
        ws.setColumnWidth(1, 1, 14)
        ws.write("Object Type", row: row, col: 0, format: .header)
        ws.write("Count", row: row, col: 1, format: .header)
        row += 1
        for (label, count) in rows {
            ws.write(label, row: row, col: 0, format: .cell)
            ws.writeCount(count, row: row, col: 1, format: .cell)
            row += 1
        }
    }

    // MARK: - Mobile Config Profiles
    // Source: `jamf-cli pro classic-mobile-config-profiles list --output json`
    // Simplified fixture shape: [{id, name}]; production adds category, site, description.

    func writeMobileConfigProfiles() throws {
        let profileRows = normalizeMobileProfiles()
        guard !profileRows.isEmpty else {
            throw CoreDashboardError.noCachedData(names: ["classic-ios-profiles"])
        }

        let categoryCounts = profileRows.reduce(into: [String: Int]()) { acc, row in
            let catStr = row["Category"] as? String ?? ""
            let cat = catStr.isEmpty ? "Uncategorized" : catStr
            acc[cat, default: 0] += 1
        }

        let ws = workbook.addSheet("Mobile Config Profiles")
        let ts = ISO8601Time.string(now)
        var row = ws.writeSheetHeader(title: t("Mobile Config Profiles"),
                                      subtitle: "Generated: \(ts)", ncols: 5)
        ws.setColumnWidth(0, 0, 34)
        ws.setColumnWidth(1, 1, 14)
        ws.setColumnWidth(2, 2, 24)
        ws.setColumnWidth(3, 3, 20)
        ws.setColumnWidth(4, 4, 44)

        let uncategorized = categoryCounts["Uncategorized"] ?? 0
        let summaryPairs: [(String, Int)] = [
            ("Total Profiles", profileRows.count),
            ("Unique Categories", categoryCounts.keys.count),
            ("Uncategorized Profiles", uncategorized),
        ]
        for (label, value) in summaryPairs {
            ws.write(label, row: row, col: 0, format: .cell)
            ws.write(value, row: row, col: 1, format: .cell)
            row += 1
        }

        row = writeCounterBlock(ws: ws, row: row,
                                title: "Profiles by Category", colHeader: "Category",
                                counts: categoryCounts, maxRows: 15)
        row += 2

        let headers = ["Profile Name", "Profile ID", "Category", "Site", "Description"]
        for (col, h) in headers.enumerated() { ws.write(h, row: row, col: col, format: .header) }
        row += 1

        let sorted = profileRows.sorted {
            let ca = $0["Category"] as? String ?? ""
            let cb = $1["Category"] as? String ?? ""
            if ca != cb { return ca < cb }
            return ($0["Profile Name"] as? String ?? "") < ($1["Profile Name"] as? String ?? "")
        }
        for item in sorted {
            for (col, header) in headers.enumerated() {
                ws.write(item[header] as? String ?? "", row: row, col: col, format: .cell)
            }
            row += 1
        }
    }

    // MARK: - Active Devices
    // Source: device-compliance rows; counts the Macs in contact, the stale ones, and the rest.

    func writeActiveDevices() throws {
        let all = try loadAllDeviceComplianceRows()
        guard !all.isEmpty else {
            throw CoreDashboardError.noCachedData(names: ["device-compliance"])
        }
        let items = keptCompliance(all)

        let total = items.count
        let stale = items.filter(isStaleDevice).count
        let active = items.filter(isActiveDevice).count
        let managed = items.filter { $0.managed == true }.count

        let ws = workbook.addSheet("Active Devices")
        let ts = ISO8601Time.string(now)
        var row = ws.writeSheetHeader(
            title: t("Active Devices"),
            subtitle: Self.subtitleText(
                ruleSubtitle(appliedStaleRule), ruleDayNote, "Generated: \(ts)"), ncols: 2,
            scope: scopeNoteText)
        ws.setColumnWidth(0, 0, 32)
        ws.setColumnWidth(1, 1, 14)

        var pairs: [(String, Int)] = [
            ("Total Computers", total),
            ("Active (in contact)", active),
            ("Stale Devices", stale),
            (Self.notCountedLabel, total - active - stale),
        ]
        // With the fleet scope on, the managed share has no meaning: every counted Mac is
        // managed or unknown, so the two rows would print a measured 0 unmanaged.
        if let leftOut = macsLeftOut {
            pairs.append(("Unmanaged Left Out", leftOut))
        } else {
            pairs += [("Managed", managed), ("Unmanaged", total - managed)]
        }
        for (label, value) in pairs {
            ws.write(label, row: row, col: 0, format: .cell)
            ws.write(value, row: row, col: 1, format: .cell)
            row += 1
        }
    }

    // MARK: - Smart Groups
    // Source: `jamf-cli pro groups list --output json`
    // Shape: [{groupPlatformId, groupJamfProId, groupName, groupType, membershipCount, smart}]

    func writeSmartGroups() throws {
        let raw = try loadLatestJSON(names: ["groups"])
        let items = (raw as? [[String: Any]]) ?? []
        guard !items.isEmpty else {
            throw CoreDashboardError.noCachedData(names: ["groups"])
        }

        let ws = workbook.addSheet("Smart Groups")
        let ts = ISO8601Time.string(now)
        var row = ws.writeSheetHeader(title: t("Smart Groups"),
                                      subtitle: "Generated: \(ts)", ncols: 7,
                                      scope: wholeFleetSheetNote(["Smart Groups"]))
        ws.setColumnWidth(0, 0, 40)
        ws.setColumnWidth(1, 1, 16)
        ws.setColumnWidth(2, 2, 16)
        ws.setColumnWidth(3, 3, 16)
        ws.setColumnWidth(4, 4, 16)
        ws.setColumnWidth(5, 5, 16)
        ws.setColumnWidth(6, 6, 16)

        let headers = ["Group Name", "Type", "Smart Group", "Member Count", "Delta", "Prior Count", "Note"]
        for (col, h) in headers.enumerated() { ws.write(h, row: row, col: col, format: .header) }
        row += 1

        let sorted = items.sorted {
            ($0["groupName"] as? String ?? "").lowercased() <
            ($1["groupName"] as? String ?? "").lowercased()
        }
        for item in sorted {
            let count = asInt(item["membershipCount"])
            let isSmart = asBool(item["smart"]) ?? false
            let isScopeFail = isSmart && count == 0
            let note = isScopeFail ? "Zero members" : ""
            let fmt: CellFormat = isScopeFail ? .red : .cell
            let groupType = (item["groupType"] as? String ?? "").capitalized
            ws.write(item["groupName"] as? String ?? "", row: row, col: 0, format: fmt)
            ws.write(groupType, row: row, col: 1, format: fmt)
            ws.write(isSmart ? "Yes" : "No", row: row, col: 2, format: fmt)
            ws.writeCount(count, row: row, col: 3, format: fmt)
            ws.write("", row: row, col: 4, format: fmt)
            ws.write("", row: row, col: 5, format: fmt)
            ws.write(note, row: row, col: 6, format: fmt)
            row += 1
        }
    }

    // MARK: - Package Lifecycle
    // Source: `jamf-cli pro packages list --output json`
    // Shape: [{id, packageName, fileName, notes, size?, ...}]. The Jamf Pro packages payload
    // has no upload date and reports `size` as "" for every package, so the date, age, size
    // and bucket columns appear only when some package carries the value.

    func writePackageLifecycle() throws {
        let raw = try loadLatestJSON(names: ["packages"])
        let items = ((raw as? [[String: Any]]) ?? []).filter { !($0.isEmpty) }
        guard !items.isEmpty else {
            throw CoreDashboardError.noCachedData(names: ["packages"])
        }

        let ws = workbook.addSheet("Package Lifecycle")
        let ts = ISO8601Time.string(now)
        var row = ws.writeSheetHeader(title: t("Package Lifecycle"),
                                      subtitle: "Generated: \(ts)", ncols: 7)
        ws.setColumnWidth(0, 0, 40)
        ws.setColumnWidth(1, 1, 40)
        ws.setColumnWidth(2, 2, 16)
        ws.setColumnWidth(3, 3, 16)
        ws.setColumnWidth(4, 4, 16)
        ws.setColumnWidth(5, 5, 16)
        ws.setColumnWidth(6, 6, 32)

        let sorted = items.sorted {
            let a = firstStringValue($0, keys: ["packageName", "name"]).lowercased()
            let b = firstStringValue($1, keys: ["packageName", "name"]).lowercased()
            return a < b
        }
        let uploadKeys = ["upload_date", "uploadDate", "dateUploaded", "created", "updated"]
        let ages = sorted.map { daysSinceDate(firstStringValue($0, keys: uploadKeys)) }
        let sizes = sorted.map { packageSizeMB($0["size"]) }
        let showAge = ages.contains { $0 != nil }
        let showSize = sizes.contains { $0 != nil }

        let summaryPairs: [(String, Int)] = [
            ("Total Packages", sorted.count),
            ("Known Sizes", sizes.filter { $0 != nil }.count),
        ]
        for (idx, (label, value)) in summaryPairs.enumerated() {
            ws.write(label, row: row, col: idx * 2, format: .header)
            ws.write(value, row: row, col: idx * 2 + 1, format: .cell)
        }
        row += 1
        if !showAge || !showSize {
            let missing = [showAge ? nil : "upload date", showSize ? nil : "size"]
                .compactMap { $0 }.joined(separator: " or ")
            ws.write("Jamf reports no \(missing) for these packages, so those columns are "
                     + "left out.", row: row, col: 0, format: .subtitle)
            row += 1
        }
        row += 1

        var headers = ["Package Name", "Filename"]
        if showAge { headers += ["Upload Date", "Age (days)", "Age Bucket"] }
        if showSize { headers.append("Size (MB)") }
        headers.append("Note")
        for (col, h) in headers.enumerated() { ws.write(h, row: row, col: col, format: .header) }
        row += 1

        for (index, pkg) in sorted.enumerated() {
            let name = firstStringValue(pkg, keys: ["packageName", "name"])
            let filename = firstStringValue(pkg, keys: ["fileName", "filename"])
            let note = pkg["notes"] as? String ?? ""
            let (bucket, fmt) = packageAgeBucket(ages[index])

            var col = 0
            func put(_ value: String) { ws.write(value, row: row, col: col, format: fmt); col += 1 }
            func put(_ value: Int?) {
                if let value { ws.write(value, row: row, col: col, format: fmt) }
                else { ws.write("", row: row, col: col, format: fmt) }
                col += 1
            }
            put(name)
            put(filename.isEmpty ? name : filename)
            if showAge {
                put(firstStringValue(pkg, keys: uploadKeys))
                put(ages[index])
                put(bucket)
            }
            if showSize {
                if let mb = sizes[index] { ws.write(mb, row: row, col: col, format: fmt) }
                else { ws.write("", row: row, col: col, format: fmt) }
                col += 1
            }
            put(note)
            row += 1
        }
    }

    /// The Age Bucket label and colour for a package's age in days.
    private func packageAgeBucket(_ days: Int?) -> (String, CellFormat) {
        guard let days else { return ("Unknown", .cell) }
        if days <= 30 { return ("0-30 days", .green) }
        if days <= 90 { return ("31-90 days", .yellow) }
        return ("91+ days", .red)
    }

    // MARK: - Mobile inventory helpers

    /// The inventory rows the mobile sheets read: the newest `mobile-devices-list`, or a
    /// newer legacy `mobile-device-inventory-details` snapshot, whose rows carry sections.
    /// Same choice the mobile screens make (`MobileFleetService.inventorySource`).
    private func loadMobileInventoryRows() -> [MobileDeviceInventoryItem] {
        mobileInventorySource()?.devices ?? []
    }

    private func mobileInventorySource() -> (url: URL, devices: [MobileDeviceInventoryItem])? {
        let newestPerKind = [
            ["mobile-devices-list", "mobile_devices_list"],
            ["mobile-device-inventory-details", "mobile_device_inventory_details"],
        ].compactMap { Self.newestSnapshot(names: $0, dataDir: dataDir) }
        guard let source = MobileFleetService.inventorySource(
            among: newestPerKind, inside: dataDir) else { return nil }
        SnapshotManifest.verify(snapshot: source.url, data: source.data)
        return (source.url, source.devices)
    }

    /// The day mobile ages are counted to: the date of the file the mobile rows come from.
    private var mobileJudging: JudgingDate {
        mobileJudgingCache.value {
            let rich = mobileInventorySource()
            let url = rich?.devices.isEmpty == false
                ? rich?.url
                : Self.newestSnapshot(
                    names: ["mobile-devices-list", "mobile_devices_list"], dataDir: dataDir)
            return .file(url.flatMap { FileManager.snapshotDate(of: $0, now: run) }, run: run)
        }
    }

    /// Whether a mobile device file is on disk and could not be read, which the sheets say
    /// beside what they leave out, with a `[warn]` line, instead of "no cached snapshot".
    /// `MobileFleetService` decides, so the Audit card, the HTML report and the sheets agree on
    /// what unreadable means; it looks in the kind folders only, so a file in the
    /// underscore-named folder or flat in the data folder, which the sheets also read, still
    /// reads as no snapshot, as before.
    private func mobileListUnreadable(sheet: String, outcome: String) -> Bool {
        guard MobileFleetService.load(dataDir: dataDir).inventoryUnreadable else { return false }
        let line = "[warn] \(sheet): the mobile device list could not be read; \(outcome)."
        if let onLine {
            onLine(.init(timestamp: Date(), level: .warn, text: line))
        } else {
            print("  " + line)
        }
        return true
    }

    /// The error that skips a mobile sheet with no rows to write. A list over the size limit
    /// keeps the message that names its size (`noCachedData`), not the general one.
    private func noMobileRows(sheet: String) -> CoreDashboardError {
        let missing = CoreDashboardError.noCachedData(names: ["mobile-devices-list"])
        if BoundedFile.sizeRefusal(forAnyOf: ["mobile-devices-list"]) != nil { return missing }
        return mobileListUnreadable(sheet: sheet, outcome: "the sheet was skipped")
            ? .nothingToShow("The mobile device list could not be read")
            : missing
    }

    /// Normalize mobile device records from the inventory rows, joined to the devices-list
    /// row with the same id, or from the devices-list alone. Fields are read through
    /// `MobileFleetService`, so the workbook and the mobile screens agree. A blank
    /// string means the snapshot does not report the field.
    func normalizeMobileInventory() -> [[String: Any]] {
        let rich = loadMobileInventoryRows()
        let light = loadMobileListRows()
        guard !rich.isEmpty else {
            return light.map { row in
                let stub = MobileDeviceInventoryItem(
                    mobileDeviceId: row.id, deviceType: row.deviceType ?? row.type)
                return mobileInventoryRow(stub, listRow: row)
            }
        }
        let listByID = Self.listRowsByID(light, rich: rich)
        return rich.map { device in
            mobileInventoryRow(device, listRow: device.mobileDeviceId.flatMap { listByID[$0] })
        }
    }

    /// The newest `mobile-devices-list` rows, whatever the inventory rows came from.
    private func loadMobileListRows() -> [MobileDeviceListRow] {
        loadLatestTyped(
            names: ["mobile-devices-list", "mobile_devices_list"],
            as: [MobileDeviceListRow].self,
            // A list in the inventory shape is read by the inventory rows instead.
            readOtherwise: MobileFleetService.isInventoryFile) ?? []
    }

    /// The list rows keyed by id, the join `MobileFleetService.Snapshot` makes (first row wins).
    private static func listRowsByID(
        _ light: [MobileDeviceListRow], rich: [MobileDeviceInventoryItem]
    ) -> [String: MobileDeviceListRow] {
        MobileFleetService.Snapshot(
            isDetected: true, lightDevices: light, richDevices: rich,
            profiles: [], sourceFile: nil, snapshotDate: nil
        ).lightDevicesByID
    }

    private func mobileInventoryRow(
        _ device: MobileDeviceInventoryItem, listRow: MobileDeviceListRow?
    ) -> [String: Any] {
        let general = device.general
        let user = device.userAndLocation
        let lastInventory = general?.lastInventoryUpdateDate ?? ""
        let factor = MobileFleetService.formFactor(of: device, listRow: listRow)
        return [
            "Jamf Pro ID": MobileFleetService.firstNonBlank(device.mobileDeviceId, listRow?.id)
                ?? "",
            "Device Name": MobileFleetService.firstNonBlank(general?.displayName, listRow?.name)
                ?? "",
            "Serial Number": MobileFleetService.serialNumber(of: device, listRow: listRow) ?? "",
            "Device Family": MobileFleetService.typeLabel(
                for: factor, deviceType: device.deviceType),
            "Managed": yesNoUnknown(MobileSummary.managedFlag(of: device)),
            "Supervised": yesNoUnknown(general?.supervised),
            "Shared iPad": yesNoUnknown(general?.sharedIpad),
            "Model": MobileFleetService.model(of: device, listRow: listRow) ?? "",
            "OS Version": general?.osVersion ?? "",
            "Username": MobileFleetService.firstNonBlank(user?.username, listRow?.username) ?? "",
            "Email": user?.emailAddress ?? "",
            "Department": user?.department ?? "",
            "Building": user?.building ?? "",
            "Last Inventory Update": lastInventory,
            "Days Since Inventory": DateParser().parse(lastInventory).map {
                max(mobileJudging.wholeDays(since: $0), 0)
            } as Any,
            "Activation Lock": yesNoUnknown(MobileFleetService.activationLockEnabled(of: device)),
            "Passcode Compliant": yesNoUnknown(MobileFleetService.passcodeCompliant(of: device)),
            "Data Protection": yesNoUnknown(MobileFleetService.dataProtected(of: device)),
            "Jailbreak Status": MobileFleetService.jailbreakStatus(of: device) ?? "",
            "Ownership": general?.deviceOwnershipType ?? "",
        ]
    }

    private func normalizeMobileProfiles() -> [[String: Any]] {
        let names = ["classic-ios-profiles", "classic_ios_profiles",
                     "classic-mobile-config-profiles", "mobile-config-profiles"]
        guard let raw = try? loadLatestJSON(names: names),
              let items = raw as? [[String: Any]] else { return [] }
        return items.map { item in
            [
                "Profile ID": "\(item["id"] ?? "")",
                "Profile Name": item["name"] as? String ?? "",
                "Category": item["category"] as? String ?? "",
                "Site": item["site"] as? String ?? "",
                "Description": item["description"] as? String ?? "",
            ]
        }
    }

    /// The counts are nil when no row answers the question: unmeasured, not zero.
    private struct MobileInventorySummary {
        var total = 0, managementUnknown = 0, assigned = 0
        var managed, unmanaged, supervised, sharedIPad, activationLock, passcodeCompliant: Int?
        var stale: Int?
        var families: [String: Int] = [:], osVersions: [String: Int] = [:]
        var models: [String: Int] = [:]
    }

    /// A count cell: the number, or "Unknown" when nothing in the snapshot measured it.
    private func countCell(_ count: Int?) -> Any {
        if let count { return count }
        return "Unknown"
    }

    private func summarizeMobileInventory(_ rows: [[String: Any]], staleDays: Int) -> MobileInventorySummary {
        var s = MobileInventorySummary(total: rows.count)
        func cell(_ row: [String: Any], _ column: String) -> String {
            row[column] as? String ?? ""
        }
        func count(_ column: String, _ value: String) -> Int? {
            let answered = rows.filter { !cell($0, column).isEmpty }
            guard !answered.isEmpty else { return nil }
            return answered.filter { cell($0, column) == value }.count
        }
        s.managed = count("Managed", "Yes")
        s.unmanaged = count("Managed", "No")
        s.managementUnknown = rows.filter { cell($0, "Managed").isEmpty }.count
        s.supervised = count("Supervised", "Yes")
        s.sharedIPad = count("Shared iPad", "Yes")
        s.activationLock = count("Activation Lock", "Yes")
        s.passcodeCompliant = count("Passcode Compliant", "Yes")
        let ages = rows.compactMap { $0["Days Since Inventory"] as? Int }
        if !ages.isEmpty { s.stale = ages.filter { $0 > staleDays }.count }
        for row in rows {
            if !cell(row, "Username").isEmpty { s.assigned += 1 }
            s.families[cell(row, "Device Family"), default: 0] += 1
            let os = cell(row, "OS Version")
            if OSVersionName.isMeasured(os) { s.osVersions[OSVersionName.normalized(os), default: 0] += 1 }
            let model = cell(row, "Model")
            if !model.isEmpty { s.models[model, default: 0] += 1 }
        }
        return s
    }

    private func yesNoUnknown(_ value: Bool?) -> String {
        guard let value else { return "" }
        return value ? "Yes" : "No"
    }

    // MARK: - Counter block helper

    /// Write a titled counter block (label + count rows) and return the next available row.
    @discardableResult
    private func writeCounterBlock(
        ws: Worksheet,
        row startRow: Int,
        title: String,
        colHeader: String,
        counts: [String: Int],
        maxRows: Int = Int.max
    ) -> Int {
        guard !counts.isEmpty else { return startRow }
        var row = startRow + 1
        ws.write(title, row: startRow, col: 0, format: .header)
        ws.write(colHeader, row: row, col: 0, format: .header)
        ws.write("Count", row: row, col: 1, format: .header)
        row += 1
        // Ties by key: a dictionary has no order, so ties (and the top N) changed run to run.
        let sorted = counts.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
        for (key, count) in sorted.prefix(maxRows) {
            ws.write(key, row: row, col: 0, format: .cell)
            ws.write(count, row: row, col: 1, format: .cell)
            row += 1
        }
        return row + 1
    }

    // MARK: - Package helpers

    private func firstStringValue(_ dict: [String: Any], keys: [String]) -> String {
        for key in keys {
            if let v = dict[key] as? String, !v.isEmpty { return v }
        }
        return ""
    }

    private func packageSizeMB(_ raw: Any?) -> Double? {
        guard let raw else { return nil }
        let bytes: Double?
        if let d = raw as? Double { bytes = d }
        else if let i = raw as? Int { bytes = Double(i) }
        else if let s = raw as? String { bytes = Double(s) }
        else { bytes = nil }
        guard let b = bytes, b > 0 else { return nil }
        return (b / 1_048_576 * 10).rounded() / 10
    }

    private func daysSinceDate(_ raw: String) -> Int? {
        guard let date = DateParser().parse(raw) else { return nil }
        return Calendar.current.dateComponents([.day], from: date, to: now).day.map { max($0, 0) }
    }

    // MARK: - Compliance Devices
    // Source: `jamf-cli pro report compliance-devices --output json` (Platform feature).
    // Silently produces no sheet if the tenant has no Platform entitlement.

    func writeComplianceDevices() throws {
        let raw = try loadLatestJSON(names: ["compliance-devices"])
        let items = (raw as? [[String: Any]]) ?? []
        guard !items.isEmpty else { return }
        let ws = workbook.addSheet("Compliance Devices")
        let ts = ISO8601Time.string(now)
        var row = ws.writeSheetHeader(title: t("Compliance Devices"),
                                      subtitle: "Generated: \(ts)", ncols: 6,
                                      scope: wholeFleetSheetNote(["Compliance Devices"]))
        ws.setColumnWidth(0, 0, 24)
        ws.setColumnWidth(1, 1, 28)
        ws.setColumnWidth(2, 5, 14)
        let hdrs = ["Benchmark", "Device", "Device ID", "Rules Passed", "Rules Failed",
                    "Compliance %"]
        for (col, h) in hdrs.enumerated() { ws.write(h, row: row, col: col, format: .header) }
        row += 1
        for item in items {
            let compliance = item["compliance"] as? String ?? ""
            let fmt: CellFormat = compliance.isEmpty ? .yellow : .cell
            ws.write(item["benchmark"] as? String ?? "", row: row, col: 0, format: .cell)
            ws.write(item["device"] as? String ?? "", row: row, col: 1, format: .cell)
            ws.write(item["deviceId"] as? String ?? "", row: row, col: 2, format: .cell)
            ws.write(asInt(item["rulesPassed"]), row: row, col: 3, format: .cell)
            ws.write(asInt(item["rulesFailed"]), row: row, col: 4, format: .cell)
            ws.write(compliance, row: row, col: 5, format: fmt)
            row += 1
        }
    }

    // MARK: - Compliance Rules
    // Source: `jamf-cli pro report compliance-rules <title> --output json`, one run per benchmark.

    func writeComplianceRules() throws {
        let raw = try loadLatestJSON(names: ["compliance-rules"])
        let items = (raw as? [[String: Any]]) ?? []
        guard !items.isEmpty else { return }
        let ws = workbook.addSheet("Compliance Rules")
        let ts = ISO8601Time.string(now)
        var row = ws.writeSheetHeader(title: t("Compliance Rules"),
                                      subtitle: "Generated: \(ts)", ncols: 8,
                                      scope: wholeFleetSheetNote(["Compliance Rules"]))
        ws.setColumnWidth(0, 0, 24)
        ws.setColumnWidth(1, 1, 40)
        ws.setColumnWidth(2, 6, 12)
        ws.setColumnWidth(7, 7, 28)
        // Rule ID goes last so the columns Power BI already reads keep their positions and types.
        let hdrs = ["Benchmark", "Rule", "Passed", "Failed", "Unknown", "Devices", "Pass Rate",
                    "Rule ID"]
        for (col, h) in hdrs.enumerated() { ws.write(h, row: row, col: col, format: .header) }
        row += 1
        for item in items {
            let pctStr = item["passRate"] as? String ?? ""
            ws.write(item["benchmark"] as? String ?? "", row: row, col: 0, format: .cell)
            ws.write(item["rule"] as? String ?? "", row: row, col: 1, format: .cell)
            ws.write(asInt(item["passed"]), row: row, col: 2, format: .cell)
            ws.write(asInt(item["failed"]), row: row, col: 3, format: .cell)
            ws.write(asInt(item["unknown"]), row: row, col: 4, format: .cell)
            ws.write(asInt(item["devices"]), row: row, col: 5, format: .cell)
            ws.write(pctStr, row: row, col: 6, format: colorForPctString(pctStr))
            ws.write(item["ruleId"] as? String ?? "", row: row, col: 7, format: .cell)
            row += 1
        }
    }

    // MARK: - DDM Status
    // Source: `jamf-cli pro report ddm-status --output json` (Platform/DDM feature).

    func writeDDMStatus() throws {
        let raw = try loadLatestJSON(names: ["ddm-status"])
        let items = (raw as? [[String: Any]]) ?? []
        guard !items.isEmpty else { return }
        let ws = workbook.addSheet("DDM Status")
        let ts = ISO8601Time.string(now)
        var row = ws.writeSheetHeader(title: t("DDM Status"),
                                      subtitle: "Generated: \(ts)", ncols: 6,
                                      scope: wholeFleetSheetNote(["DDM Status"]))
        ws.setColumnWidth(0, 0, 40)
        ws.setColumnWidth(1, 2, 14)
        ws.setColumnWidth(3, 5, 14)
        let hdrs = ["Source", "Type", "Devices", "Declarations", "Successful", "Unsuccessful"]
        for (col, h) in hdrs.enumerated() { ws.write(h, row: row, col: col, format: .header) }
        row += 1
        for item in items {
            let unsuccessful = asInt(item["unsuccessful"])
            let fmt: CellFormat = (unsuccessful ?? 0) > 0 ? .yellow : .cell
            ws.write(item["source"] as? String ?? "", row: row, col: 0, format: .cell)
            ws.write(item["type"] as? String ?? "", row: row, col: 1, format: .cell)
            ws.writeCount(asInt(item["devices"]), row: row, col: 2, format: .cell)
            ws.writeCount(asInt(item["declarations"]), row: row, col: 3, format: .cell)
            ws.writeCount(asInt(item["successful"]), row: row, col: 4, format: .cell)
            ws.writeCount(unsuccessful, row: row, col: 5, format: fmt)
            row += 1
        }
    }

    // MARK: - Blueprint Status
    // Source: `jamf-cli pro report blueprint-status --output json` (Platform/DDM feature).

    func writeBlueprintStatus() throws {
        let raw = try loadLatestJSON(names: ["blueprint-status"])
        let items = (raw as? [[String: Any]]) ?? []
        guard !items.isEmpty else { return }
        let ws = workbook.addSheet("Blueprint Status")
        let ts = ISO8601Time.string(now)
        var row = ws.writeSheetHeader(title: t("Blueprint Status"),
                                      subtitle: "Generated: \(ts)", ncols: 6,
                                      scope: wholeFleetSheetNote(["Blueprint Status"]))
        ws.setColumnWidth(0, 0, 36)
        ws.setColumnWidth(1, 2, 16)
        ws.setColumnWidth(3, 5, 14)
        let hdrs = ["Name", "State", "Scope", "Failed", "Pending", "Succeeded"]
        for (col, h) in hdrs.enumerated() { ws.write(h, row: row, col: col, format: .header) }
        row += 1
        for item in items {
            let failed = asInt(item["failed"])
            let fmt: CellFormat = (failed ?? 0) > 0 ? .yellow : .cell
            ws.write(item["name"] as? String ?? "", row: row, col: 0, format: .cell)
            ws.write(item["state"] as? String ?? "", row: row, col: 1, format: .cell)
            ws.writeCount(asInt(item["scope"]), row: row, col: 2, format: .cell)
            ws.writeCount(failed, row: row, col: 3, format: fmt)
            ws.writeCount(asInt(item["pending"]), row: row, col: 4, format: .cell)
            ws.writeCount(asInt(item["succeeded"]), row: row, col: 5, format: .cell)
            row += 1
        }
    }

    // MARK: - DDM Device Status
    // Source: `ddm-device-status` snapshot (ReportEngine+DeviceScan, jamf-cli
    // `pro declarative-device-management status-items` per DDM-enabled Mac). One row per device.

    func writeDDMDeviceStatus() throws {
        let raw = try loadLatestJSON(names: ["ddm-device-status"])
        let items = (raw as? [[String: Any]]) ?? []
        guard !items.isEmpty else { return }
        let ws = workbook.addSheet("DDM Device Status")
        let ts = ISO8601Time.string(now)
        var row = ws.writeSheetHeader(title: t("DDM Device Status"),
                                      subtitle: "Generated: \(ts)", ncols: 11,
                                      scope: wholeFleetSheetNote(["DDM Device Status"]))
        ws.setColumnWidth(0, 0, 10)
        ws.setColumnWidth(1, 1, 30)
        ws.setColumnWidth(2, 5, 14)
        ws.setColumnWidth(6, 10, 26)
        let hdrs = ["Device ID", "Name", "OS", "Reported", "Declarations", "Failing",
                    "Pending Version", "Install State", "Failure Reason", "Report Date", "Scanned"]
        let fileStamp = scanFileStamp("ddm-device-status")
        for (col, h) in hdrs.enumerated() { ws.write(h, row: row, col: col, format: .header) }
        row += 1
        for item in items {
            let decls = (item["declarations"] as? [[String: Any]]) ?? []
            // Only an invalid declaration fails; an inactive one is a state (as on the DDM screen).
            let failing = decls.filter { ($0["valid"] as? Bool) == false }.count
            let reported = (item["ddmReported"] as? Bool) ?? false
            let su = (item["softwareUpdate"] as? [String: Any]) ?? [:]
            let failure = su["failureReason"] as? String ?? ""
            let fmt: CellFormat = (failing > 0 || !failure.isEmpty) ? .yellow : .cell
            ws.write(item["deviceId"] as? String ?? "", row: row, col: 0, format: .cell)
            ws.write(item["name"] as? String ?? "", row: row, col: 1, format: .cell)
            ws.write(item["osVersion"] as? String ?? "", row: row, col: 2, format: .cell)
            ws.write(reported ? "Yes" : "Not reported", row: row, col: 3,
                    format: reported ? .cell : .yellow)
            ws.write(decls.count, row: row, col: 4, format: .cell)
            ws.write(failing, row: row, col: 5, format: fmt)
            ws.write(su["pendingOSVersion"] as? String ?? "", row: row, col: 6, format: .cell)
            ws.write(su["installState"] as? String ?? "", row: row, col: 7, format: .cell)
            ws.write(failure, row: row, col: 8, format: fmt)
            ws.write(item["reportDate"] as? String ?? "", row: row, col: 9, format: .cell)
            ws.write(scannedText(item, fileStamp: fileStamp), row: row, col: 10, format: .cell)
            row += 1
        }
    }

    // MARK: - MDM Command Health
    // Source: `mdm-command-health` snapshot (ReportEngine+DeviceScan, jamf-cli
    // `pro classic-computer-history get <id> --subset commands` per Mac).

    func writeMDMCommandHealth() throws {
        let raw = try loadLatestJSON(names: ["mdm-command-health"])
        let items = (raw as? [[String: Any]]) ?? []
        guard !items.isEmpty else { return }
        let ws = workbook.addSheet("MDM Command Health")
        let ts = ISO8601Time.string(now)
        var row = ws.writeSheetHeader(title: t("MDM Command Health"),
                                      subtitle: "Generated: \(ts)", ncols: 7)
        ws.setColumnWidth(0, 0, 10)
        ws.setColumnWidth(1, 1, 30)
        ws.setColumnWidth(2, 4, 14)
        ws.setColumnWidth(5, 5, 60)
        ws.setColumnWidth(6, 6, 26)
        let hdrs = ["Device ID", "Name", "Failed", "Pending",
                    "Oldest Pending (days)", "Failed Commands", "Scanned"]
        let fileStamp = scanFileStamp("mdm-command-health")
        for (col, h) in hdrs.enumerated() { ws.write(h, row: row, col: col, format: .header) }
        row += 1
        // Worst first: most failures, then oldest pending.
        let sorted = items.sorted {
            let a = (asInt($0["failedCount"]) ?? 0, asInt($0["oldestPendingDays"]) ?? 0)
            let b = (asInt($1["failedCount"]) ?? 0, asInt($1["oldestPendingDays"]) ?? 0)
            return a > b
        }
        for item in sorted {
            let failed = asInt(item["failedCount"])
            let oldest = asInt(item["oldestPendingDays"])
            let stale = (oldest ?? 0) >= DeviceScanBuilders.pendingAgeThresholdDays
            ws.write(item["deviceId"] as? String ?? "", row: row, col: 0, format: .cell)
            ws.write(item["name"] as? String ?? "", row: row, col: 1, format: .cell)
            ws.writeCount(failed, row: row, col: 2, format: (failed ?? 0) > 0 ? .yellow : .cell)
            ws.writeCount(asInt(item["pendingCount"]), row: row, col: 3, format: .cell)
            if let oldest { ws.write(oldest, row: row, col: 4, format: stale ? .yellow : .cell) }
            else { ws.write("", row: row, col: 4, format: .cell) }
            let names = (item["failedCommands"] as? [String]) ?? []
            ws.write(names.joined(separator: "; "), row: row, col: 5, format: .cell)
            ws.write(scannedText(item, fileStamp: fileStamp), row: row, col: 6, format: .cell)
            row += 1
        }
    }

    /// The stamp of the scan snapshot the sheet reads, for rows an older build wrote.
    private func scanFileStamp(_ kind: String) -> Date? {
        (try? latestSnapshot(names: [kind])).map(\.url)
            .flatMap { CloudStorage.trustedSnapshotTimestamp(of: $0) }
    }

    /// A row's scan time (`scannedAt`, else its file's stamp); blank when unknown.
    private func scannedText(_ item: [String: Any], fileStamp: Date?) -> String {
        DeviceScanPasses.scanDate(item["scannedAt"] as? String, fileStamp: fileStamp)
            .map(ISO8601Time.string) ?? ""
    }

    // MARK: - Protect Overview
    // Source: `jamf-cli protect overview --output json` (gated on protect.enabled).
    // Rows carry section, resource and value, plus `status` when jamf-cli highlights a line.

    func writeProtectOverview() throws {
        var items: [[String: Any]] = []
        var failure: Error?
        do {
            items = (try loadLatestJSON(names: ["protect-overview"]) as? [[String: Any]]) ?? []
        } catch {
            failure = error
        }
        let agents = protectAgentHealth()?.health
        guard !items.isEmpty || agents != nil else {
            if let failure { throw failure }
            return
        }
        // Missing or refused by name is already logged by the reader; a file that is there but
        // not JSON would otherwise vanish behind the agents block.
        if let failure, !(failure is CoreDashboardError) {
            onLine?(.init(timestamp: Date(), level: .warn, text:
                "[warn] Protect Overview: protect-overview could not be read; "
                    + "the tab holds the Protect agents block only"))
        }
        let ws = workbook.addSheet("Protect Overview")
        let ts = ISO8601Time.string(now)
        var row = ws.writeSheetHeader(title: t("Protect Overview"),
                                      subtitle: "Generated: \(ts)", ncols: 3,
                                      scope: wholeFleetSheetNote(["Protect Overview"]))
        ws.setColumnWidth(0, 0, 24)
        ws.setColumnWidth(1, 1, 32)
        ws.setColumnWidth(2, 2, 24)
        for (col, h) in ["Section", "Resource", "Value"].enumerated() {
            ws.write(h, row: row, col: col, format: .header)
        }
        row += 1
        for item in items {
            let status = (item["status"] as? String ?? "").lowercased()
            let fmt: CellFormat = status == "red" ? .red : status == "yellow" ? .yellow : .cell
            ws.write(item["section"] as? String ?? "", row: row, col: 0, format: .cell)
            ws.write(item["resource"] as? String ?? "", row: row, col: 1, format: .cell)
            ws.write(item["value"] as? String ?? "", row: row, col: 2, format: fmt)
            row += 1
        }
        if let agents { writeProtectAgentsBlock(agents, on: ws, from: row) }
    }

    /// The Protect agents findings below the overview rows: one row each, then the reasons.
    private func writeProtectAgentsBlock(
        _ agents: ProtectAgentHealth, on ws: Worksheet, from start: Int
    ) {
        var row = start + 1
        ws.write("Protect agents", row: row, col: 0, format: .header)
        ws.write("Value", row: row, col: 1, format: .header)
        ws.write("Compared with / why not evaluated", row: row, col: 2, format: .header)
        row += 1
        for line in agents.reportRows {
            ws.write(line.finding, row: row, col: 0, format: .cell)
            ws.write(line.value, row: row, col: 1, format: .cell)
            ws.write(line.detail, row: row, col: 2, format: .cell)
            row += 1
        }
        for note in agents.reportNotesWithHeldBack {
            ws.write(note, row: row, col: 0, format: .cell)
            row += 1
        }
    }

    /// `ProtectAgentHealthLoader` over the `protect-computers` file this report's pickers chose,
    /// decoded from the same bytes the Protect Computers tab writes from.
    func protectAgentHealth() -> ProtectAgentHealthLoader.Result? {
        protectAgents.value {
            let names = ["protect-computers"]
            // One pick gives the rows and the file that dates them.
            let picked = try? latestSnapshot(names: names)
            // No pick: not collected. A pick with no bytes: the read failed.
            guard let file = snapshotData.urls.withLock({ $0[names] }) else { return nil }
            let bytes = picked?.data
            guard let bytes,
                  let rows = try? JSONDecoder().decode(
                      [ProtectComputerRow].self, from: bytes.nullAsEmptyList)
            else {
                // A file the reader refused has its reason; one that is no list gets one.
                if bytes != nil {
                    BoundedFile.noteOtherRefusal(
                        kind: "protect-computers", reason: BoundedFile.notAListReason)
                }
                _ = protectAgentsUnread.value { true }
                onLine?(.init(timestamp: Date(), level: .warn, text:
                    "[warn] Protect agents left out of the workbook: the newest "
                        + "protect-computers file could not be read"))
                return nil
            }
            AttentionLog.noteReadable(names)
            return ProtectAgentHealthLoader.load(
                dataDir: dataDir, computers: rows, computersFile: file)
        }
    }

    /// Protect Overview's agents block reads `protect-computers` too. When a tab asked for it
    /// and that file is there but gave no agents, the run is partial whether or not the Protect
    /// Computers tab, which fails by name on a file that is not JSON, was ticked.
    func damagedProtectAgentsFailure(alreadyNamed failures: [SheetFailure]) -> SheetFailure? {
        let names = ["protect-computers"]
        // Set only for a file that did not decode: an empty list gives no agents either.
        guard protectAgentsUnread.built == true,
              !failures.contains(where: { $0.sheet == "Protect Computers" })
        else { return nil }
        let error = SnapshotUnreadableError(names: names)
        var failure = SheetRegistry.failure(sheet: "Protect agents", error: error)
        failure.plain = error.englishDescription
        return failure
    }

    // MARK: - Protect Alerts
    // Source: `jamf-cli protect alerts list --output json` (gated on protect.enabled).
    // `computer` is the host name and `analytics` the fired analytics' names, comma-joined.

    func writeProtectAlerts() throws {
        let raw = try loadLatestJSON(names: ["protect-alerts"])
        let items = (raw as? [[String: Any]]) ?? []
        guard !items.isEmpty else { return }
        let ws = workbook.addSheet("Protect Alerts")
        let ts = ISO8601Time.string(now)
        var row = ws.writeSheetHeader(title: t("Protect Alerts"),
                                      subtitle: "Generated: \(ts)", ncols: 6)
        ws.setColumnWidth(0, 0, 28)
        ws.setColumnWidth(1, 1, 36)
        ws.setColumnWidth(2, 3, 16)
        ws.setColumnWidth(4, 5, 22)
        let hdrs = ["Host", "Analytics", "Severity", "Status", "Event Type", "Created"]
        for (col, h) in hdrs.enumerated() { ws.write(h, row: row, col: col, format: .header) }
        row += 1
        for item in items {
            // A Resolved or AutoResolved alert is listed with its status but not coloured as live.
            let severity = ProtectAlertRow.isOpen(status: item["status"] as? String)
                ? (item["severity"] as? String ?? "").lowercased() : ""
            let fmt: CellFormat = severity == "high" || severity == "critical" ? .red
                : severity == "medium" ? .yellow : .cell
            ws.write(item["computer"] as? String ?? "", row: row, col: 0, format: .cell)
            ws.write(item["analytics"] as? String ?? "", row: row, col: 1, format: .cell)
            ws.write(item["severity"] as? String ?? "", row: row, col: 2, format: fmt)
            ws.write(item["status"] as? String ?? "", row: row, col: 3, format: .cell)
            ws.write(item["eventType"] as? String ?? "", row: row, col: 4, format: .cell)
            ws.write(item["created"] as? String ?? "", row: row, col: 5, format: .cell)
            row += 1
        }
    }

    // MARK: - Protect Computers
    // Source: `jamf-cli protect computers list --output json` (gated on protect.enabled).
    // `hostname` is lower case, `plan` is the plan's name, `fullDiskAccess` is Protect's status.

    func writeProtectComputers() throws {
        let raw = try loadLatestJSON(names: ["protect-computers"])
        let items = (raw as? [[String: Any]]) ?? []
        guard !items.isEmpty else { return }
        let ws = workbook.addSheet("Protect Computers")
        let ts = ISO8601Time.string(now)
        var row = ws.writeSheetHeader(title: t("Protect Computers"),
                                      subtitle: "Generated: \(ts)", ncols: 13,
                                      scope: wholeFleetSheetNote(["Protect Computers"]))
        ws.setColumnWidth(0, 0, 26)
        ws.setColumnWidth(1, 1, 18)
        ws.setColumnWidth(2, 2, 24)
        ws.setColumnWidth(3, 3, 14)
        ws.setColumnWidth(4, 5, 18)
        ws.setColumnWidth(6, 7, 14)
        ws.setColumnWidth(8, 8, 18)
        ws.setColumnWidth(9, 9, 30)
        ws.setColumnWidth(10, 12, 18)
        let hdrs = ["Host", "Serial", "Plan", "OS", "Status", "Last Connection",
                    "Web Protection", "Full Disk Access", "Signatures Version",
                    "Last Disconnection Reason", "Signatures Behind", "Agent Behind",
                    "Disconnected Over 24 h"]
        // Per-row statuses, used only when they line up with these rows (one decode of one file).
        let macs = protectAgentHealth()?.health.macs
        let statuses = macs?.count == items.count ? macs : nil
        for (col, h) in hdrs.enumerated() { ws.write(h, row: row, col: col, format: .header) }
        row += 1
        let firstDataRow = row
        for item in items {
            let osStr: String
            if let maj = asInt(item["osMajor"]), let min = asInt(item["osMinor"]),
               let pat = asInt(item["osPatch"]) {
                osStr = "\(maj).\(min).\(pat)"  // workbook text is unchanged: keeps "x.y.0"
            } else {
                osStr = item["osString"] as? String ?? ""
            }
            ws.write(item["hostname"] as? String ?? "", row: row, col: 0, format: .cell)
            ws.write(item["serial"] as? String ?? "", row: row, col: 1, format: .cell)
            ws.write(item["plan"] as? String ?? "", row: row, col: 2, format: .cell)
            ws.write(osStr, row: row, col: 3, format: .cell)
            ws.write(item["connectionStatus"] as? String ?? "", row: row, col: 4, format: .cell)
            ws.write(item["lastConnection"] as? String ?? "", row: row, col: 5, format: .cell)
            let webFmt: CellFormat =
                (item["webProtectionActive"] as? Bool == false) ? .yellow : .cell
            let access = item["fullDiskAccess"] as? String
            let diskFmt: CellFormat =
                ProtectComputerRow.fullDiskAccessGranted(access) == false ? .yellow : .cell
            ws.write(asBool(item["webProtectionActive"]).map { $0 ? "Yes" : "No" } ?? "",
                     row: row, col: 6, format: webFmt)
            ws.write(access ?? "", row: row, col: 7, format: diskFmt)
            // A number cell, so it sorts; blank when Protect reported none.
            if let version = asInt(item["signaturesVersion"]) {
                ws.write(version, row: row, col: 8, format: .cell)
            } else {
                ws.write("", row: row, col: 8, format: .cell)
            }
            ws.write(item["lastDisconnectionReason"] as? String ?? "",
                     row: row, col: 9, format: .cell)
            let status = statuses?[row - firstDataRow]
            for (offset, state) in [status?.signaturesBehind, status?.agentBehind,
                                    status?.disconnected].enumerated() {
                let text = state == .yes ? "Yes" : state == .no ? "No" : ""
                ws.write(text, row: row, col: 10 + offset, format: state == .yes ? .yellow : .cell)
            }
            row += 1
        }
    }

    // MARK: - Protect Plans
    // Source: `jamf-cli protect plans list --output json` (gated on protect data present).
    // Reference columns are names; jamf-cli omits a reference that is not assigned.

    func writeProtectPlans() throws {
        let raw = try loadLatestJSON(names: ["protect-plans"])
        let items = (raw as? [[String: Any]]) ?? []
        guard !items.isEmpty else {
            throw CoreDashboardError.noCachedData(names: ["protect-plans"])
        }

        let ws = workbook.addSheet("Protect Plans")
        let ts = ISO8601Time.string(now)
        var row = ws.writeSheetHeader(title: t("Protect Plans"),
                                      subtitle: "Generated: \(ts)", ncols: 7)
        ws.setColumnWidth(0, 0, 28)
        ws.setColumnWidth(1, 2, 12)
        ws.setColumnWidth(3, 5, 28)
        ws.setColumnWidth(6, 6, 48)

        let hdrs = ["Plan Name", "Log Level", "Auto Update", "Action Configuration",
                    "Telemetry", "USB Control Set", "Unified Logging Filter Sets"]
        for (col, h) in hdrs.enumerated() { ws.write(h, row: row, col: col, format: .header) }
        row += 1

        let sorted = items.sorted {
            let a = ($0["name"] as? String ?? "").lowercased()
            let b = ($1["name"] as? String ?? "").lowercased()
            return a < b
        }
        for item in sorted {
            let logFilterSets = item["unifiedLoggingFilterSets"] as? String ?? ""
            ws.write(item["name"] as? String ?? "", row: row, col: 0, format: .cell)
            ws.write(item["logLevel"] as? String ?? "", row: row, col: 1, format: .cell)
            ws.write(boolToYesNo(item["autoUpdate"]), row: row, col: 2, format: .cell)
            ws.write(item["actionConfig"] as? String ?? "", row: row, col: 3, format: .cell)
            ws.write(item["telemetry"] as? String ?? "", row: row, col: 4, format: .cell)
            ws.write(item["usbControlSet"] as? String ?? "", row: row, col: 5, format: .cell)
            ws.write(logFilterSets, row: row, col: 6, format: .cell)
            row += 1
        }
        // The same rule as `ProtectPlanRow`'s decoder, over the dictionaries this tab read.
        let plans = items.map {
            ProtectPlanRow(
                name: nil, logLevel: nil, autoUpdate: nil, telemetry: nil,
                usbControlSet: PlanReference(
                    present: $0.keys.contains("usbControlSet"), value: $0["usbControlSet"]),
                preventListSets: PlanReference(
                    present: $0.keys.contains("preventListSets"), value: $0["preventListSets"]))
        }
        guard let configuration = ProtectConfiguration.counts(plans: plans) else { return }
        row += 1
        // Sets no plan uses follow the plan counts; none are written for a list never collected.
        for (label, value) in configuration.reportRows
            + ProtectSetAttachment.load(dataDir: dataDir).reportRows {
            ws.write(label, row: row, col: 0, format: .cell)
            ws.write(value, row: row, col: 1, format: .cell)
            row += 1
        }
    }

    // MARK: - Protect Threat Overview
    // Source: `jamf-cli protect alerts list --output json` (gated on protect data present).
    // Severity-sorted triage view of protect alerts.

    func writeProtectThreatOverview() throws {
        let raw = try loadLatestJSON(names: ["protect-alerts"])
        let items = (raw as? [[String: Any]]) ?? []
        guard !items.isEmpty else {
            throw CoreDashboardError.noCachedData(names: ["protect-alerts"])
        }

        let severityRank: [String: Int] = [
            "critical": 0, "high": 1, "medium": 2, "low": 3, "info": 4,
        ]
        let rows = items.map { item -> [String: String] in
            return [
                "Device": item["computer"] as? String ?? "",
                "Type": item["eventType"] as? String ?? "",
                "Severity": item["severity"] as? String ?? "",
                "Date": item["created"] as? String ?? "",
                "Status": item["status"] as? String ?? "",
                "Analytics": item["analytics"] as? String ?? "",
            ]
        }.sorted { a, b in
            let ra = severityRank[(a["Severity"] ?? "").lowercased()] ?? 99
            let rb = severityRank[(b["Severity"] ?? "").lowercased()] ?? 99
            if ra != rb { return ra < rb }
            return (a["Date"] ?? "") < (b["Date"] ?? "")
        }

        let ws = workbook.addSheet("Protect Threat Overview")
        let ts = ISO8601Time.string(now)
        var row = ws.writeSheetHeader(title: t("Protect Threat Overview"),
                                      subtitle: "Generated: \(ts)", ncols: 6)
        ws.setColumnWidth(0, 0, 28)
        ws.setColumnWidth(1, 1, 26)
        ws.setColumnWidth(2, 2, 12)
        ws.setColumnWidth(3, 3, 22)
        ws.setColumnWidth(4, 4, 14)
        ws.setColumnWidth(5, 5, 28)

        let hdrs = ["Device", "Type", "Severity", "Date", "Status", "Analytics"]
        for (col, h) in hdrs.enumerated() { ws.write(h, row: row, col: col, format: .header) }
        row += 1

        for r in rows {
            let severity = ProtectAlertRow.isOpen(status: r["Status"])
                ? (r["Severity"] ?? "").lowercased() : ""
            let fmt: CellFormat = (severity == "critical" || severity == "high") ? .red
                : severity == "medium" ? .yellow : .cell
            ws.write(r["Device"] ?? "", row: row, col: 0, format: .cell)
            ws.write(r["Type"] ?? "", row: row, col: 1, format: .cell)
            ws.write(r["Severity"] ?? "", row: row, col: 2, format: fmt)
            ws.write(r["Date"] ?? "", row: row, col: 3, format: .cell)
            ws.write(r["Status"] ?? "", row: row, col: 4, format: .cell)
            ws.write(r["Analytics"] ?? "", row: row, col: 5, format: .cell)
            row += 1
        }
    }

    // MARK: - Patch Summary Dashboard
    // Source: patch-status + device-compliance snapshots.

    func writePatchSummaryDashboard() throws {
        guard let patchItems = loadLatestTyped(
            names: ["patch-status", "patch_status"],
            as: [PatchStatusRow].self
        ), !patchItems.isEmpty else {
            throw CoreDashboardError.noCachedData(names: ["patch-status"])
        }

        // Whole fleet: the ratio rescales `patch-status` totals, which Jamf counts over every
        // Mac and the scope cannot recount.
        let dcList = try loadAllDeviceComplianceRows()
        guard !dcList.isEmpty else {
            throw CoreDashboardError.noCachedData(names: ["device-compliance"])
        }

        let totalEnrolled = dcList.count
        let activeCount = dcList.filter(isActiveDevice).count
        let inactiveCount = totalEnrolled - activeCount
        let activeRatio = totalEnrolled > 0 ? Double(activeCount) / Double(totalEnrolled) : 0.0

        struct PatchRow {
            let title: String
            let latest: String
            let adjTotal: Int
            let adjSecondary: Int
            /// Nil for a title with no devices: it has no share, so no band.
            let adjPct: Double?
        }

        let patchRows: [PatchRow] = patchItems.compactMap { item in
            // Totals are rescaled through Double below, which traps on a value near Int.max.
            guard PatchStatusService.hasUsableCounts(item) else { return nil }
            let total = item.total
            let primary = item.onLatest
            let adjTotal = total > 0 ? Int((Double(total) * activeRatio).rounded()) : 0
            let adjPrimary = min(
                primary > 0 ? Int((Double(primary) * activeRatio).rounded()) : 0,
                adjTotal
            )
            let adjPct = adjTotal > 0 ? Double(adjPrimary) / Double(adjTotal) : nil
            return PatchRow(
                title: item.title,
                latest: item.latest,
                adjTotal: adjTotal,
                adjSecondary: max(adjTotal - adjPrimary, 0),
                adjPct: adjPct
            )
        }

        let totalTitles = patchRows.count
        let fleetPct = PatchStatusService.fleetCompliancePct(patchItems)
        let measured = patchRows.compactMap { row in row.adjPct.map { (row, $0) } }
        let excellent = measured.filter { $0.1 >= 0.95 }.count
        let good = measured.filter { $0.1 >= 0.80 && $0.1 < 0.95 }.count
        let warning = measured.filter { $0.1 >= 0.50 && $0.1 < 0.80 }.count
        let critical = measured.filter { $0.1 < 0.50 }.count
        let top10 = measured.sorted { $0.1 < $1.1 }.prefix(10)

        let ws = workbook.addSheet("Patch Summary Dashboard")
        let ts = ISO8601Time.string(now)
        var row = ws.writeSheetHeader(
            title: t("Patch Summary Dashboard"),
            subtitle: Self.subtitleText(
                "Source: patch-status + device-compliance",
                ruleSubtitle(appliedStaleRule, window: "Active window"), ruleDayNote,
                "Generated: \(ts)"),
            ncols: 9
        )
        ws.setColumnWidth(0, 0, 32)
        ws.setColumnWidth(1, 1, 20)

        // Fleet Overview section
        ws.write("FLEET OVERVIEW", row: row, col: 0, format: .header)
        row += 1
        for (label, value) in [("Total Computers", totalEnrolled),
                               ("Active Computers", activeCount),
                               ("Inactive Computers", inactiveCount)] {
            ws.write(label, row: row, col: 0, format: .cell)
            ws.write(value, row: row, col: 1, format: .cell)
            row += 1
        }
        let activeRatioPct = config.percentFormat.text(activeRatio * 100)
        ws.write("Active Device Ratio", row: row, col: 0, format: .cell)
        ws.write(activeRatioPct, row: row, col: 1, format: .cell)
        row += 1
        // The ratio rescales every title's totals, so with no Mac in contact they all read 0.
        if activeCount == 0 {
            let days = appliedStaleRule.days
            ws.write("No Mac is in contact within \(days) days, so each title's adjusted totals "
                     + "read 0.", row: row, col: 0, format: .subtitle)
            row += 1
        }
        row += 1

        // Patch Statistics section
        ws.write("PATCH STATISTICS", row: row, col: 0, format: .header)
        row += 1
        ws.write("Total Patch Titles", row: row, col: 0, format: .cell)
        ws.write(totalTitles, row: row, col: 1, format: .cell)
        // The bands below count only the titles that have devices.
        ws.write("\(measured.count) with devices", row: row, col: 2, format: .cell)
        row += 1
        ws.write("Fleet Compliance (devices on latest)", row: row, col: 0, format: .cell)
        ws.write(config.percentFormat.text(fleetPct),
                 row: row, col: 1, format: .cell)
        row += 1
        ws.write("Fully Compliant (\u{2265}95%)", row: row, col: 0, format: .cell)
        ws.write(excellent, row: row, col: 1, format: .cell)
        row += 1
        ws.write("High Risk (<50%)", row: row, col: 0, format: .cell)
        ws.write(critical, row: row, col: 1, format: .cell)
        row += 2

        // Compliance Distribution section
        ws.write("COMPLIANCE DISTRIBUTION", row: row, col: 0, format: .header)
        row += 1
        for h in ["Status", "Completion Range", "Titles"] {
            let col = ["Status", "Completion Range", "Titles"].firstIndex(of: h)!
            ws.write(h, row: row, col: col, format: .header)
        }
        row += 1
        let tiers: [(String, String, Int)] = [
            ("Excellent (\u{2265}95%)", "\u{2265}95%", excellent),
            ("Good (80\u{2013}95%)", "80\u{2013}95%", good),
            ("Warning (50\u{2013}80%)", "50\u{2013}80%", warning),
            ("Critical (<50%)", "<50%", critical),
        ]
        for (label, rng, count) in tiers {
            ws.write(label, row: row, col: 0, format: .cell)
            ws.write(rng, row: row, col: 1, format: .cell)
            ws.write(count, row: row, col: 2, format: .cell)
            row += 1
        }
        row += 1

        // Top 10 Critical Patches section
        ws.setColumnWidth(0, 0, 44)
        ws.setColumnWidth(1, 3, 22)
        ws.write("TOP 10 CRITICAL PATCHES (Lowest Adjusted Completion)", row: row, col: 0,
                 format: .header)
        row += 1
        let top10Hdrs = ["Title", "Latest Version", "Adjusted Completion %", "Out of Date (Adj)"]
        for (col, h) in top10Hdrs.enumerated() { ws.write(h, row: row, col: col, format: .header) }
        row += 1
        for (pr, pct) in top10 {
            let adjPctStr = config.percentFormat.text(pct * 100)
            ws.write(pr.title, row: row, col: 0, format: .cell)
            ws.write(pr.latest, row: row, col: 1, format: .cell)
            ws.write(adjPctStr, row: row, col: 2, format: Self.colorForPct(pct * 100))
            ws.write(pr.adjSecondary, row: row, col: 3, format: .cell)
            row += 1
        }
    }

    // MARK: - Device Security State
    // Source: computers snapshot (SECURITY + diskEncryption sections).

    func writeDeviceSecurityState() throws {
        let raw = try loadLatestJSON(names: Self.computersKinds)
        let every = (raw as? [[String: Any]]) ?? []
        guard !every.isEmpty else {
            throw CoreDashboardError.noCachedData(names: ["computers"])
        }
        let items = keptComputers(every)

        struct DeviceSecurityRow {
            let name: String
            let serial: String
            let fileVault: String
            let sip: String
            let firewall: String
            let gatekeeper: String
            let bootstrapToken: String
            let hardwareEncrypted: Bool?
            var neverInventoried = false
        }

        let rows: [DeviceSecurityRow] = items.compactMap { item in
            guard let general = item["general"] as? [String: Any] else { return nil }
            let name = general["name"] as? String ?? ""
            let serial = (item["hardware"] as? [String: Any])?["serialNumber"] as? String ?? ""
            // Its security fields are Jamf's placeholders, not readings: a row with no values.
            if NeverInventoried.isNeverInventoried(computer: item) {
                return DeviceSecurityRow(name: name, serial: serial, fileVault: "", sip: "",
                                         firewall: "", gatekeeper: "", bootstrapToken: "",
                                         hardwareEncrypted: nil, neverInventoried: true)
            }

            // The raw value, so on_values of "true"/"false" judge it; only the cell maps them.
            let fileVaultStr = FileVaultValue.raw(computer: item) ?? ""

            let security = item["security"] as? [String: Any]
            let sipStr = security?["sipStatus"] as? String ?? ""
            let firewallRaw = security?["firewallEnabled"]
            let firewallStr: String
            if let b = asBool(firewallRaw) { firewallStr = b ? "ENABLED" : "DISABLED" }
            else { firewallStr = "" }
            let gatekeeperStr = security?["gatekeeperStatus"] as? String ?? ""
            let bootstrapStr = bootstrapEscrowText(security)

            let hasAny = !fileVaultStr.isEmpty || !sipStr.isEmpty || !firewallStr.isEmpty
                || !gatekeeperStr.isEmpty || !bootstrapStr.isEmpty
            guard hasAny else { return nil }
            return DeviceSecurityRow(name: name, serial: serial, fileVault: fileVaultStr,
                                     sip: sipStr, firewall: firewallStr, gatekeeper: gatekeeperStr,
                                     bootstrapToken: bootstrapStr,
                                     hardwareEncrypted: HardwareEncryption.isHardwareEncrypted(
                                        computer: item))
        }

        // Every Mac left out is a measured empty tab, not a missing source.
        guard !rows.isEmpty || items.isEmpty else {
            throw CoreDashboardError.noCachedData(names: ["computers"])
        }

        let ws = workbook.addSheet("Device Security State")
        let ts = ISO8601Time.string(now)
        var row = ws.writeSheetHeader(
            title: t("Device Security State"),
            subtitle: "Source: computers (security sections) | Generated: \(ts)",
            ncols: 7, scope: scopeNoteText)
        ws.setColumnWidth(0, 0, 32)
        ws.setColumnWidth(1, 1, 18)
        ws.setColumnWidth(2, 6, 16)

        let hdrs = ["Device Name", "Serial", "FileVault", "SIP", "Firewall",
                    "Gatekeeper", "Bootstrap Token"]
        for (col, h) in hdrs.enumerated() { ws.write(h, row: row, col: col, format: .header) }
        row += 1

        let policy = config.resolvedSecurityPolicy
        let sorted = rows.sorted { $0.name.lowercased() < $1.name.lowercased() }
        for r in sorted {
            ws.write(r.name, row: row, col: 0, format: .cell)
            ws.write(r.serial, row: row, col: 1, format: .cell)
            if r.neverInventoried {
                for col in 2...6 { ws.write("No Data", row: row, col: col, format: .cell) }
                row += 1
                continue
            }
            ws.write(Self.fileVaultCell(policy.fileVaultLabel(
                        r.fileVault, hardwareEncrypted: r.hardwareEncrypted)),
                     row: row, col: 2, format: securityVerdictFormat(
                        .fileVault, r.fileVault, hardwareEncrypted: r.hardwareEncrypted))
            ws.write(r.sip, row: row, col: 3,
                     format: securityVerdictFormat(.sip, r.sip, hardwareEncrypted: nil))
            ws.write(r.firewall, row: row, col: 4,
                     format: securityVerdictFormat(.firewall, r.firewall, hardwareEncrypted: nil))
            ws.write(r.gatekeeper, row: row, col: 5,
                     format: securityVerdictFormat(
                        .gatekeeper, r.gatekeeper, hardwareEncrypted: nil))
            let escrowed = SecurityControlPolicy.reading(r.bootstrapToken)
            ws.write(r.bootstrapToken, row: row, col: 6,
                     format: escrowed.map { $0 ? CellFormat.green : .red } ?? .cell)
            row += 1
        }
    }

    /// A FileVault cell: jamf-cli's `fileVault2Enabled` Bool reads as Jamf's own words, so a
    /// sheet never shows a bare "true" beside "ENCRYPTED" from another Mac.
    static func fileVaultCell(_ label: String) -> String {
        switch label.lowercased() {
        case "true", "1": "ENCRYPTED"
        case "false", "0": "UNENCRYPTED"
        default: label
        }
    }

    /// Bootstrap token escrow as the sheet shows it. Jamf Pro reports it as
    /// `bootstrapTokenEscrowedStatus` (ESCROWED, NOT_ESCROWED, NOT_SUPPORTED); a snapshot with
    /// the older Bool key still reads. `bootstrapTokenAllowed` says whether escrow is
    /// permitted, not whether the token is escrowed, so it never stands in.
    private func bootstrapEscrowText(_ security: [String: Any]?) -> String {
        let status = (security?["bootstrapTokenEscrowedStatus"] as? String)?
            .trimmingCharacters(in: .whitespaces) ?? ""
        if !status.isEmpty { return status }
        guard let escrowed = asBool(security?["bootstrapTokenEscrowed"]) else { return "" }
        return escrowed ? "ESCROWED" : "NOT ESCROWED"
    }

    /// Green when the control passes under the workspace's policy, red when it fails, amber
    /// for a warning; neutral when the value says nothing or the policy does not count it.
    private func securityVerdictFormat(
        _ control: SecurityControl, _ value: String, hardwareEncrypted: Bool?
    ) -> CellFormat {
        let verdict = config.resolvedSecurityPolicy.verdict(
            for: control, value: value, hardwareEncrypted: hardwareEncrypted)
        switch verdict {
        case .pass: return .green
        case .fail: return .red
        case .warning: return .yellow
        case .ignored, .unknown: return .cell
        }
    }

    // MARK: - Mobile Supervision Status
    // Source: mobile-devices-list (or a newer legacy mobile-device-inventory-details) snapshot.
    // Per-family aggregate of supervised/unsupervised counts.

    func writeMobileSupervisionStatus() throws {
        let everyRow = normalizeMobileInventory()
        guard !everyRow.isEmpty else { throw noMobileRows(sheet: "Mobile Supervision Status") }
        let mobileRows = keptMobile(everyRow).kept

        var perFamily: [String: (total: Int, supervised: Int, unsupervised: Int)] = [:]
        for r in mobileRows {
            let family = (r["Device Family"] as? String ?? "").trimmingCharacters(in: .whitespaces)
            let key = family.isEmpty ? "Unknown" : family
            var bucket = perFamily[key] ?? (total: 0, supervised: 0, unsupervised: 0)
            bucket.total += 1
            if (r["Supervised"] as? String) == "Yes" { bucket.supervised += 1 }
            else if (r["Supervised"] as? String) == "No" { bucket.unsupervised += 1 }
            perFamily[key] = bucket
        }

        let ws = workbook.addSheet("Mobile Supervision Status")
        let ts = ISO8601Time.string(now)
        var row = ws.writeSheetHeader(title: t("Mobile Supervision Status"),
                                      subtitle: "Generated: \(ts)", ncols: 5, scope: scopeNoteText)
        ws.setColumnWidth(0, 0, 22)
        ws.setColumnWidth(1, 4, 16)

        let hdrs = ["Device Family", "Total", "Supervised", "Unsupervised", "% Supervised"]
        for (col, h) in hdrs.enumerated() { ws.write(h, row: row, col: col, format: .header) }
        row += 1

        for (family, counts) in perFamily.sorted(by: { $0.key < $1.key }) {
            let pct = counts.total > 0
                ? config.percentFormat.text(Double(counts.supervised) / Double(counts.total) * 100)
                : config.percentFormat.text(0)
            ws.write(family, row: row, col: 0, format: .cell)
            ws.write(counts.total, row: row, col: 1, format: .cell)
            ws.write(counts.supervised, row: row, col: 2, format: .cell)
            ws.write(counts.unsupervised, row: row, col: 3, format: .cell)
            ws.write(pct, row: row, col: 4, format: .cell)
            row += 1
        }
    }

    // MARK: - OS Currency
    // Source: SOFA cache at `<workspace>/jamf-cli-data/sofa/<platform>_data_feed.json`.
    // Mirrors Python CoreDashboard._write_os_currency.

    func writeOSCurrency() throws {
        let noDataNote = "SOFA feed unavailable — enable network access or check sofa.enabled"

        // Load SOFA feeds from this workspace's dataDir directly.
        // dataDir is already the jamf-cli-data directory for this profile.
        let sofaSnapshot = SOFAFeedService.load(dataDir: dataDir)

        let ws = workbook.addSheet("OS Currency")
        let ts = ISO8601Time.string(now)
        let headers = [
            "Platform", "OS Family", "Latest Version", "Build", "Released",
            "Days Since Release", "Actively Exploited CVEs",
            "Fleet On Latest", "Fleet Behind", "% On Latest",
        ]
        var row = ws.writeSheetHeader(
            title: t("OS Currency"),
            subtitle: "Source: SOFA (sofa.macadmins.io) | Generated: \(ts)",
            ncols: headers.count, scope: osCurrencyScopeNote
        )
        ws.setColumnWidth(0, 1, 18)
        ws.setColumnWidth(2, 9, 16)

        guard !sofaSnapshot.rows.isEmpty else {
            ws.write(noDataNote, row: row, col: 0, format: .cell)
            return
        }

        for (col, h) in headers.enumerated() { ws.write(h, row: row, col: col, format: .header) }
        row += 1

        // Build macOS and mobile os_version → count lookups from cached snapshots.
        let macosCounts = macosOSCounts()
        // Per SOFA feed: an Apple TV is judged against tvOS and a Vision Pro against visionOS,
        // never counted into the iOS row (`MobileSummary.device`).
        let mobileCounts = mobileOSCounts()
        func osCounts(of platform: String) -> [String: Int]? {
            if platform == "macOS" { return macosCounts }
            return SOFAFeedService.mobileFeeds.first {
                SOFAFeedService.platformLabels[$0] == platform
            }.flatMap { feed in mobileCounts.map { $0[feed] ?? [:] } }
        }

        // Collect family majors per platform to detect EOL devices.
        var familyMajors: [String: Set<Int>] = [:]
        for entry in sofaSnapshot.rows {
            let majorTuple = SOFAFeedService.versionTuple(entry.productVersion)
            if !majorTuple.isEmpty {
                familyMajors[entry.platform, default: []].insert(majorTuple[0])
            }
        }

        for entry in sofaSnapshot.rows {
            let counts = osCounts(of: entry.platform)

            ws.write(entry.platform, row: row, col: 0, format: .cell)
            ws.write(entry.osFamily, row: row, col: 1, format: .cell)
            ws.write(entry.productVersion, row: row, col: 2, format: .cell)
            ws.write(entry.build, row: row, col: 3, format: .cell)
            ws.write(entry.releaseDate.isEmpty ? "\u{2014}" : entry.releaseDate,
                     row: row, col: 4, format: .cell)
            if let days = entry.daysSinceRelease {
                ws.write(days, row: row, col: 5, format: .cell)
            } else {
                ws.write("\u{2014}", row: row, col: 5, format: .cell)
            }
            if let cves = entry.activelyExploitedCVEs {
                ws.write(cves, row: row, col: 6, format: cves > 0 ? .red : .cell)
            } else {
                ws.write("\u{2014}", row: row, col: 6, format: .cell)
            }

            if let counts {
                let (onLatest, behind) = SOFAFeedService.fleetCurrency(
                    latestVersion: entry.productVersion, osCounts: counts)
                let total = onLatest + behind
                ws.write(onLatest, row: row, col: 7, format: .cell)
                ws.write(behind, row: row, col: 8, format: .cell)
                if total > 0 {
                    let pct = config.percentFormat.text(Double(onLatest) / Double(total) * 100)
                    ws.write(pct, row: row, col: 9, format: .cell)
                } else {
                    ws.write("\u{2014}", row: row, col: 9, format: .cell)
                }
            } else {
                for col in 7...9 { ws.write("\u{2014}", row: row, col: col, format: .cell) }
            }
            row += 1
        }

        // EOL row: devices on majors older than every SOFA-tracked major.
        // tvOS and visionOS follow the two older platforms, so existing rows keep their place.
        let eolSources = ["macOS", "iOS / iPadOS", "tvOS", "visionOS"]
        for platform in eolSources {
            guard let counts = osCounts(of: platform) else { continue }
            let majors = familyMajors[platform] ?? []
            let (eolDevices, eolVersions) = SOFAFeedService.fleetEOLCount(
                familyMajors: majors, osCounts: counts)
            guard eolDevices > 0 else { continue }
            ws.write(platform, row: row, col: 0, format: .cell)
            ws.write("Out of support (EOL)", row: row, col: 1, format: .red)
            let eolLabel = "\(eolVersions) version\(eolVersions == 1 ? "" : "s") older than all supported releases"
            ws.write(eolLabel, row: row, col: 2, format: .red)
            for col in 3...6 { ws.write("\u{2014}", row: row, col: col, format: .cell) }
            ws.write(0, row: row, col: 7, format: .cell)
            ws.write(eolDevices, row: row, col: 8, format: .red)
            ws.write(config.percentFormat.text(0), row: row, col: 9, format: .cell)
            row += 1
        }
    }

    /// Returns {osVersion: count} for macOS from the cached security report. nil when the report
    /// is there and was refused or does not decode: the rows then show a dash, not 0 Macs on the
    /// latest release (`mobileOSCounts` does the same).
    func macosOSCounts() -> [String: Int]? {
        guard let items = loadLatestTyped(names: ["security"], as: [SecurityReportItem].self)
        else { return BoundedFile.refusalSentence(forAnyOf: ["security"]) == nil ? [:] : nil }
        var counts: [String: Int] = [:]
        for item in items {
            if case .osVersion(let v) = item {
                let ver = v.osVersion.trimmingCharacters(in: .whitespacesAndNewlines)
                guard OSVersionName.isMeasured(ver) else { continue }
                counts[OSVersionName.normalized(ver), default: 0] += v.count
            }
        }
        return counts
    }

    /// {SOFA feed slug: {osVersion: count}} from the cached mobile inventory; the feed is the
    /// one `MobileSummary.device` judges the device against. nil when the mobile list could not
    /// be read: the rows then show a dash, not 0 devices on the latest release.
    private func mobileOSCounts() -> [String: [String: Int]]? {
        var counts: [String: [String: Int]] = [:]
        let rows = loadMobileInventoryRows()
        if rows.isEmpty, mobileListUnreadable(
            sheet: "OS Currency", outcome: "its mobile device counts are left out") {
            return nil
        }
        let kept = fleetScope.partition(rows, managed: MobileSummary.managedFlag(of:)).kept
        // The list row names the model an inventory row leaves null, which picks the feed (an
        // Apple TV is tvOS), as on the Devices list and the Health Audit card.
        let listByID = Self.listRowsByID(loadMobileListRows(), rich: rows)
        for item in kept {
            let ver = item.general?.osVersion ?? ""
            guard OSVersionName.isMeasured(ver),
                  let feed = MobileSummary.device(
                    item, listRow: item.mobileDeviceId.flatMap { listByID[$0] }).os?.feed
            else { continue }
            counts[feed, default: [:]][OSVersionName.normalized(ver), default: 0] += 1
        }
        return counts
    }

    // MARK: - Protect Plans helper

    /// Convert a Bool/Int/String value to "Yes" / "No" / "".
    private func boolToYesNo(_ value: Any?) -> String {
        guard let b = asBool(value) else { return "" }
        return b ? "Yes" : "No"
    }

    // MARK: - Executive Summary sheet

    /// Aggregated fleet KPIs collected from cached snapshots. Every field is optional;
    /// nil means the source snapshot was absent — rendered as "—" in the sheet.
    struct ExecutiveSummaryMetrics: Sendable {
        var totalDevices: Int?
        var managedCount: Int?
        /// Macs the fleet scope left out; nil when it left none out or could not count them.
        /// Set, it replaces the managed count, which would read as every Mac counted.
        var unmanagedLeftOut: Int?
        var securityScore: Double?
        var securityGrade: SecurityScore.Grade?
        /// The scored factors, listed under the score.
        var securityScoreParts: [SecurityScore.Part] = []
        var patchFleetCompliancePct: Double?
        var fileVaultPct: Double?
        var sipPct: Double?
        var firewallPct: Double?
        /// The stale threshold the four tier counts were bucketed under, which names their
        /// day ranges.
        var staleDays = 30
        var recentCount: Int?
        var offlineCount: Int?
        var inactiveCount: Int?
        var dormantCount: Int?
        /// Macs in no tier: no usable date, a date in the future or no Jamf binary.
        var unagedCount: Int?
        var actionItemsP0: Int?
        var actionItemsP1: Int?
        /// FileVault-off Macs the hardware rule counts apart (warning or not counted).
        var fileVaultOffHardwareEncrypted: Int?
        /// Values P0 and P1 leave out because Jamf did not report them.
        var p0NotReported: Int?
        var p1NotReported: Int?
        /// What the fleet scope left out, in English; nil with the switch off. The sheet's row
        /// and the model's prompt read this one string.
        var scopeNote: String?
    }

    /// Assemble `ExecutiveSummaryMetrics` from the cached jamf-cli snapshots in `dataDir`.
    /// Delegates to three focused helpers, each targeting one snapshot source.
    private func buildExecutiveMetrics() -> ExecutiveSummaryMetrics {
        var m = ExecutiveSummaryMetrics()
        applySecurityMetrics(to: &m)
        applyPatchMetric(to: &m)
        applyStaleAndManaged(to: &m)
        m.scopeNote = scopeNoteText
        return m
    }

    /// Workbook-free access to the SAME aggregates the Executive Summary sheet
    /// renders. Used by `ReportNarrative` (F3) so the AI narrative is grounded
    /// in exactly the sheet's numbers — never a second aggregation path.
    static func executiveMetrics(
        config: ReportConfig, dataDir: URL, now: Date = Date()
    ) -> ExecutiveSummaryMetrics {
        CoreDashboard(config: config, dataDir: dataDir, workbook: Workbook(), now: now)
            .buildExecutiveMetrics()
    }

    /// Populate security-derived fields from the cached `security` snapshot.
    private func applySecurityMetrics(to m: inout ExecutiveSummaryMetrics) {
        guard let items = loadLatestTyped(names: ["security"],
                                          as: [SecurityReportItem].self) else { return }
        for item in items {
            guard case .summary(let s) = item else { continue }
            let basis = securityBasis(items: items)
            let total = basis?.total ?? s.data.totalDevices ?? 0
            m.totalDevices = keptMacTotal ?? s.data.totalDevices
            applySecurityControlPcts(to: &m, data: s.data, total: total, fleet: basis?.shares)
            if let basis {
                applySecurityScoreAndActions(to: &m, basis: basis)
            }
            break
        }
    }

    /// The security snapshot's counts under the workspace's policy: what summary.json and the
    /// Security Posture screen take P0, P1 and the score from. Nil without a summary section.
    func securityFleet(items: [SecurityReportItem]) -> SecurityFleetCounts? {
        let policy = config.resolvedSecurityPolicy
        return SecurityFleetCounts.build(
            items: items, hardware: hardwareFor(policy), policy: policy)
    }

    /// The hardware-encryption index under `policy`, read once per report.
    func hardwareFor(_ policy: SecurityControlPolicy) -> [String: Bool] {
        hardwareIndex.value { HardwareEncryption.index(dataDir: dataDir, for: policy) }
    }

    /// Populate per-control coverage percentages from a security summary.
    private func applySecurityControlPcts(
        to m: inout ExecutiveSummaryMetrics,
        data: SecuritySummaryData,
        total: Int,
        fleet: SecurityFleetCounts?
    ) {
        guard total > 0 else { return }
        func share(_ control: SecurityControl, _ reported: Int?) -> Double? {
            (fleet.map { $0.onCount(control, reported: reported) } ?? reported)
                .map { Double($0) / Double(total) * 100 }
        }
        m.fileVaultPct = share(.fileVault, data.fileVaultEncrypted)
        m.sipPct = share(.sip, data.sipEnabled)
        m.firewallPct = share(.firewall, data.firewallEnabled)
    }

    /// One row per scored factor under the Security Score: its share of Macs and its points.
    func scoreFactorRows(_ m: ExecutiveSummaryMetrics) -> [(String, String)] {
        let score = SecurityScore(
            value: m.securityScore ?? 0, grade: m.securityGrade ?? .f,
            parts: m.securityScoreParts, missing: [])
        let rule = appliedStaleRule
        return m.securityScoreParts.map { part in
            let label = part.factor.label(staleDays: rule.days, staleBasis: rule.basis)
            // A share of the few Macs that reported reads as a pass rate without this note.
            let note = part.unreportedNote(label: label, format: config.percentFormat)
                .map { " · " + $0 } ?? ""
            return ("Score — \(label)",
                    "\(config.percentFormat.text(part.share)) · "
                    + String(format: "%.1f pts", score.points(of: part)) + note)
        }
    }

    /// Compute the weighted security score, grade, and P0/P1 action item counts.
    private func applySecurityScoreAndActions(
        to m: inout ExecutiveSummaryMetrics,
        basis: SecurityBasis
    ) {
        // The same factors and inputs as summary.json's securityScore and the Security
        // Posture screen. A recounted score reads the kept Macs' rows and keeps the agent
        // factor over the whole fleet.
        let factors = config.resolvedScoreFactors
        let sources = SecurityScoreInputs.load(
            dataDir: dataDir, factors: factors, computerDates: computerDates(for: config.staleRule),
            scope: basis.recounted ? macScope : .whole, keys: basis.recounted ? macKeys : nil)
        let score = SecurityScoreCalculator.score(
            factors: factors,
            measures: SecurityScoreInputs.measures(
                for: factors, fleet: basis.shares, wholeFleet: basis.recounted ? basis.whole : nil,
                wholeFleetMacs: scopeRun?.wholeMacs, sources: sources, config: config, now: now,
                checkedIn: macJudging))
        m.securityScoreParts = score.parts
        if !score.parts.isEmpty {
            m.securityScore = score.value
            m.securityGrade = score.grade
        }
        // P0 and P1 are Jamf's own counts over every Mac, whatever the scope.
        m.actionItemsP0 = basis.whole.p0
        m.actionItemsP1 = basis.whole.p1
        m.p0NotReported = basis.whole.p0NotReported
        m.p1NotReported = basis.whole.p1NotReported
        m.fileVaultOffHardwareEncrypted = basis.shares.fileVaultOffHardwareEncrypted
    }

    /// One "<control> not reported" row per control with Macs that did not report it, for the
    /// summary block of the Security Posture sheet.
    private func notReportedFields(_ fleet: SecurityFleetCounts?) -> [(String, String)] {
        SecurityControl.allCases.compactMap { control in
            guard let n = fleet?.controls[control]?.notReported, n > 0 else { return nil }
            return ("\(CompliancePostureService.label(control)) Not Reported", "\(n)")
        }
    }

    /// Populate patch compliance % from the cached `patch-status` snapshot.
    private func applyPatchMetric(to m: inout ExecutiveSummaryMetrics) {
        guard let rows = loadLatestTyped(names: ["patch-status", "patch_status"],
                                          as: [PatchStatusRow].self) else { return }
        m.patchFleetCompliancePct = PatchStatusService.fleetCompliancePct(rows)
    }

    /// Populate managed count + stale tier buckets from the cached `device-compliance` snapshot.
    /// A Mac's tier follows its stale age under the stale rule: the oldest of the dates
    /// `stale_basis` lists, which is the row's check-in day count (`days_since_contact`, or
    /// legacy `days_since_checkin`) unless the basis counts more.
    private func applyStaleAndManaged(to m: inout ExecutiveSummaryMetrics) {
        m.staleDays = config.staleRule.days
        guard let all = loadLatestTyped(
            names: Self.complianceKinds, as: [DeviceComplianceRow].self), !all.isEmpty
        else { return }
        let items = keptCompliance(all)
        m.unmanagedLeftOut = macsLeftOut
        m.managedCount = macsLeftOut == nil ? items.filter { $0.managed == true }.count : nil
        let rule = config.staleRule
        let computers = computerDates(for: rule)
        let applied = rule.applied(computers: computers)
        var tierCounts: [StaleDeviceService.Tier: Int] = [:]
        for tier in StaleDeviceService.Tier.allCases { tierCounts[tier] = 0 }
        var unaged = 0
        for item in items {
            let age = item.staleAge(applied, computers: computers, judging: macJudging)
            // "Recent" is the Macs in contact, the verdict Active Devices gives: no usable date,
            // a future date or no Jamf binary is in no tier.
            guard let tier = StaleDeviceService.Tier.tier(
                    forAge: age, staleDays: rule.days, flagged: item.stale == true),
                  tier != .recent || isActive(item, rule: rule)
            else { unaged += 1; continue }
            tierCounts[tier, default: 0] += 1
        }
        m.unagedCount = unaged
        m.recentCount = tierCounts[.recent]
        m.offlineCount = tierCounts[.offline]
        m.inactiveCount = tierCounts[.inactive]
        m.dormantCount = tierCounts[.dormant]
    }

    /// The Executive Summary's tier row label, naming the day range of the stale threshold the
    /// counts used ("Recent (0–30d)", "Stale — Offline (31–90d)" at the default). English, as
    /// every workbook label is.
    private static func tierLabel(_ tier: StaleDeviceService.Tier, staleDays: Int) -> String {
        let range = tier.dayRange(staleDays: staleDays, separator: "–")
        switch tier {
        case .recent: return "Recent (\(range))"
        case .offline: return "Stale — Offline (\(range))"
        case .inactive: return "Stale — Inactive (\(range))"
        case .dormant: return "Stale — Dormant (\(range))"
        }
    }

    /// Pure render helper: write metric rows from `metrics` into `ws`.
    /// Emits "—" for any nil field. Extracted for testability — test exercises
    /// this directly without touching the snapshot loader.
    ///
    /// - Parameter subtitle: Sheet subtitle, typically built by `writeExecutiveSummary`
    ///   using `snapshotSubtitle` so the data-age label reflects the actual snapshot date.
    func renderExecutiveSummaryRows(
        into ws: Worksheet,
        metrics m: ExecutiveSummaryMetrics,
        subtitle: String = "Fleet KPIs · KPI source: security + patch-status + device-compliance",
        aiNarrative: String? = nil
    ) {
        var row = ws.writeSheetHeader(
            title: t("Executive Summary"),
            subtitle: subtitle,
            ncols: 2
        )
        ws.setColumnWidth(0, 0, 36)
        ws.setColumnWidth(1, 1, 24)

        let dash = "—"
        let scoreLabel: String = {
            guard let v = m.securityScore, let g = m.securityGrade else { return dash }
            return config.percentFormat.numberText(v) + " / 100 (\(g.rawValue))"
        }()

        func fmtPct(_ d: Double?) -> String {
            guard let d else { return dash }
            return config.percentFormat.text(d)
        }
        func fmtInt(_ n: Int?) -> String {
            guard let n else { return dash }
            return "\(n)"
        }

        var metricRows: [(String, String)] = [
            ("Security Score", scoreLabel),
            ("Total Computers", fmtInt(m.totalDevices)),
            m.unmanagedLeftOut.map { ("Unmanaged Left Out", fmtInt($0)) }
                ?? ("Managed Devices", fmtInt(m.managedCount)),
        ]
        if let note = m.scopeNote { metricRows.append(("Unmanaged Devices", note)) }
        metricRows += [
            ("Patch Fleet Compliance", fmtPct(m.patchFleetCompliancePct)),
            ("FileVault Coverage", fmtPct(m.fileVaultPct)),
            ("SIP Coverage", fmtPct(m.sipPct)),
            ("Firewall Coverage", fmtPct(m.firewallPct)),
            // "Recent" is healthy — only Offline/Inactive/Dormant are stale.
            (Self.tierLabel(.recent, staleDays: m.staleDays), fmtInt(m.recentCount)),
            (Self.tierLabel(.offline, staleDays: m.staleDays), fmtInt(m.offlineCount)),
            (Self.tierLabel(.inactive, staleDays: m.staleDays), fmtInt(m.inactiveCount)),
            (Self.tierLabel(.dormant, staleDays: m.staleDays), fmtInt(m.dormantCount)),
            ("P0 Action Items (FV/SIP/FW gaps)", fmtInt(m.actionItemsP0)),
            ("P1 Action Items (Gatekeeper gaps)", fmtInt(m.actionItemsP1)),
        ]
        metricRows.insert(contentsOf: scoreFactorRows(m), at: 1)
        if let n = m.fileVaultOffHardwareEncrypted, n > 0,
           let at = metricRows.firstIndex(where: { $0.0 == "FileVault Coverage" }) {
            metricRows.insert((SecurityFleetCounts.hardwareEncryptedRowLabel, "\(n)"), at: at + 1)
        }
        // The tiers hold the Macs in contact and the stale ones; say how many are in neither.
        let dormantLabel = Self.tierLabel(.dormant, staleDays: m.staleDays)
        if let n = m.unagedCount, n > 0,
           let at = metricRows.firstIndex(where: { $0.0 == dormantLabel }) {
            metricRows.insert((Self.notCountedLabel, "\(n)"), at: at + 1)
        }
        // A Mac whose value Jamf did not report is in neither P0 nor P1; say how many.
        for (after, label, count) in [
            ("P1 Action Items (Gatekeeper gaps)", "P1 Not Reported (Gatekeeper values)",
             m.p1NotReported),
            ("P0 Action Items (FV/SIP/FW gaps)", "P0 Not Reported (FV/SIP/FW values)",
             m.p0NotReported),
        ] {
            if let n = count, n > 0, let at = metricRows.firstIndex(where: { $0.0 == after }) {
                metricRows.insert((label, "\(n)"), at: at + 1)
            }
        }

        ws.write("Metric", row: row, col: 0, format: .header)
        ws.write("Value", row: row, col: 1, format: .header)
        row += 1

        for (label, value) in metricRows {
            ws.write(label, row: row, col: 0, format: .cell)
            ws.write(value, row: row, col: 1, format: .cell)
            row += 1
        }

        // F3: AI narrative block — present only on GUI-generated reports.
        // Formula-injection neutralization is automatic on every write.
        if let narrative = aiNarrative, !narrative.isEmpty {
            row += 1
            ws.write("AI-Generated Summary", row: row, col: 0, format: .header)
            row += 1
            ws.mergeRange(firstRow: row, firstCol: 0, lastRow: row, lastCol: 1,
                          value: narrative, format: .cell)
            row += 1
            ws.write("AI-generated summary — verify against the metrics above.",
                     row: row, col: 0, format: .cell)
        }
    }

    /// Sheet 1: fleet KPIs aggregated from cached snapshots. Gracefully omits
    /// any metric whose source snapshot is absent. Throws `SheetSkippable` only
    /// when no source data is available at all.
    func writeExecutiveSummary() throws {
        let metrics = buildExecutiveMetrics()
        let hasAnyData = metrics.totalDevices != nil
            || metrics.patchFleetCompliancePct != nil
            || metrics.recentCount != nil
        guard hasAnyData else {
            throw CoreDashboardError.noCachedData(names: ["security", "patch-status",
                                                           "device-compliance"])
        }

        // Build the subtitle with a "Data as of" clause when any headline KPI snapshot
        // predates today (skip-expensive preset). Only the three headline-KPI kinds are
        // checked — "inventory-summary" is always-run (today) and would suppress the
        // clause permanently if included.
        let ts = ISO8601Time.string(now)
        // Only a snapshot that gave a figure dates the sheet: a damaged file dates nothing.
        let read = (metrics.totalDevices == nil ? [] : ["security"])
            + (metrics.patchFleetCompliancePct == nil ? [] : ["patch-status", "patch_status"])
            + (metrics.recentCount == nil ? [] : Self.complianceKinds)
        let subtitle = snapshotSubtitle(
            names: read,
            generated: ts,
            prefix: Self.subtitleText(
                "KPI source: security + patch-status + device-compliance", ruleDayNote)
        )

        let ws = workbook.addSheet("Executive Summary")
        renderExecutiveSummaryRows(into: ws, metrics: metrics, subtitle: subtitle,
                                   aiNarrative: aiNarrative)
    }

    // MARK: - Cover sheet

    /// Sheet 2: workbook manifest and generation metadata.
    /// Self-documents every sheet so a first-time reader knows what to click.
    func writeCoverSheet() throws {
        let ws = workbook.addSheet("Cover")
        let ts = ISO8601Time.string(now)
        ws.setColumnWidth(0, 0, 42)
        ws.setColumnWidth(1, 1, 60)

        // Title row (merged across 2 cols via mergeRange)
        ws.mergeRange(firstRow: 0, firstCol: 0, lastRow: 0, lastCol: 1,
                      value: "\(ProductName.display) \u{00B7} Fleet Posture Report", format: .title)
        ws.freezePane(row: 1, col: 0)
        ws.writeSiteScopeNote(row: 1)

        var row = 2

        // Generation metadata block
        let profile = provenance?.profile
        let cliVersion = provenance?.jamfCLIVersion ?? "unknown"
        var metadataRows: [(String, String)] = [
            ("Generated", ts),
            ("Profile", (profile?.isEmpty ?? true) ? "default" : (profile ?? "default")),
            ("jamf-cli version", cliVersion),
            ("Run ID", provenance?.runID ?? "—"),
            ("Tenant URL", provenance?.jamfTenantURL ?? "—"),
            ("Operator", provenance?.operatorUserHost ?? "—"),
        ]
        if !protectOnly { metadataRows.append(("Enrolled Devices", "see Fleet Overview sheet")) }
        if let note = scopeNoteText { metadataRows.append(("Unmanaged Devices", note)) }
        ws.write("Field", row: row, col: 0, format: .header)
        ws.write("Value", row: row, col: 1, format: .header)
        row += 1
        for (label, value) in metadataRows {
            ws.write(label, row: row, col: 0, format: .cell)
            ws.write(value, row: row, col: 1, format: .cell)
            row += 1
        }
        row += 1

        // How-to-read section
        ws.write("How to read this workbook", row: row, col: 0, format: .header)
        row += 1
        ws.write("Every tab of this workbook is listed below, in tab order.",
                 row: row, col: 0, format: .cell)
        row += 2

        // Sheet manifest table: its rows are written by `writeCoverManifest` once the
        // workbook's tabs are known and in order.
        ws.write("Sheet Manifest", row: row, col: 0, format: .header)
        ws.write("Description", row: row, col: 1, format: .header)
    }

    /// Lists the workbook's tabs on the Cover, in tab order: run after every tab is written and
    /// `Workbook.arrange(by:)`. `extra` describes tabs other writers add (custom EA tabs).
    static func writeCoverManifest(in workbook: Workbook, extra: [String: String] = [:]) {
        guard let ws = workbook.sheet(named: "Cover") else { return }
        var row = (ws.cells.map(\.row).max() ?? 0) + 1
        let descriptions = sheetManifestDescriptions().merging(extra) { own, _ in own }
        for (i, tab) in workbook.worksheets.enumerated() {
            ws.write("\(i + 1). \(tab.name)", row: row, col: 0, format: .cell)
            ws.write(descriptions[tab.name] ?? "", row: row, col: 1, format: .cell)
            row += 1
        }
    }

    /// One-line description for every tab a report workbook can hold.
    static func sheetManifestDescriptions() -> [String: String] {
        [
            "Executive Summary": "Fleet KPIs at a glance: security score + band, fleet size, "
                + "patch compliance %, key control coverage, and stale device tiers.",
            "Cover": "This sheet — workbook guide and sheet manifest.",
            "Compliance Posture": "Executive summary: compliance %, security controls, "
                + "patch coverage, RAG-coded.",
            "Fleet Overview": "Total enrolled devices, categories, and OS distribution "
                + "from jamf-cli overview.",
            "Security Posture": "FileVault, SIP, Gatekeeper, Firewall — count and % for "
                + "every enrolled computer.",
            "Patch Compliance": "Per-title patch coverage: on-latest vs. on-other vs. "
                + "total, compliance %.",
            "Device Compliance": "Per-device managed/stale status and days since last "
                + "check-in.",
            "Audit Summary": "jamf-cli health audit findings categorised by severity.",
            "Inventory Summary": "Model + OS version combinations ranked by device count.",
            "Hardware Models": "Top 20 computer hardware models by device count.",
            "Mobile Fleet Summary": "Mobile device totals: managed, supervised, stale, "
                + "family and OS breakdown.",
            "Mobile Inventory": "Full mobile device roster with user assignment, "
                + "compliance, and staleness.",
            "Policy Health": "Policy counts and config findings from jamf-cli "
                + "policy-status.",
            "Profile Status": "Configuration profiles that reported install errors, with "
                + "error and device counts.",
            "Mobile Config Profiles": "Mobile configuration profiles with category "
                + "breakdown.",
            "App Status": "Managed apps that reported install errors, with error and "
                + "device counts.",
            "Software Installs": "Top software titles and install counts.",
            "Package Lifecycle": "Packages with upload age and size when Jamf reports "
                + "them; highlights stale packages.",
            "EA Coverage": "Raw EA result values per device (all EAs, all computers).",
            "EA Definitions": "Extension attribute definitions: name, data type, "
                + "description.",
            "Environment Stats": "Count of policies, profiles, scripts, packages, "
                + "smart groups, EAs.",
            "Check-in Health": "Devices checked in vs. overdue relative to configured "
                + "threshold.",
            "Management Health": "MDM profile expiry, approval and capability, enrollment "
                + "token expiry, and other management findings per Mac.",
            "Active Devices": "Active vs. stale vs. unmanaged device counts.",
            "Group Hygiene": "Smart/static groups with zero members — candidates for "
                + "cleanup.",
            "Patch Failures": "Per-device patch policy failures with last action and "
                + "attempt count.",
            "Update Status": "MDM software update plan states and device totals.",
            "Update Failures": "Devices and plans with update errors.",
            "Smart Groups": "All smart groups with member counts; zero-member groups "
                + "highlighted.",
            "Compliance Devices": "Platform compliance: per-device rules passed/failed "
                + "(requires Platform entitlement).",
            "Compliance Rules": "Platform compliance: per-rule pass rate across the "
                + "fleet.",
            "DDM Status": "Declarative Device Management source status and "
                + "declaration results.",
            "Blueprint Status": "Blueprint deployment state — failed, pending, "
                + "succeeded counts.",
            "DDM Device Status": "Per-device DDM declaration and software-update status "
                + "(works on-prem; from the per-device scan).",
            "MDM Command Health": "Per-device failed and pending MDM commands from the "
                + "Classic command history.",
            "Protect Overview": "Jamf Protect instance summary (requires Protect "
                + "entitlement).",
            "Protect Alerts": "Open Protect alerts with severity and event type.",
            "Protect Computers": "Protect-enrolled computers with plan, status, access "
                + "grants, and whether signatures, agent and connection are current.",
            "mSCP Compliance": "Per-baseline band distribution: No Data / Pass / Low / "
                + "Med-Low / Medium / High with count and percent.",
            "Server and Admin Health": "The Jamf Pro server's own credentials, such as the "
                + "built-in certificate authority, with days left, the Jamf Pro notifications this "
                + "login sees and, when turned on, admin hygiene counts, or why one could not "
                + "be read.",
            "Deployment Health": "App Installers deployments and patch policies with the share "
                + "of their own Macs that failed, judged against the organization's warning and "
                + "critical levels; deployed versus latest version, pinned or lagging.",
            "Management Settings": "The server's SSO, check-in, re-enrollment and log "
                + "retention settings as Jamf Pro reports them, with when each group last "
                + "changed, and its restricted-software record count; not judged.",
            "Action Logs": "How many mass actions (delete, wipe, lock, unmanage) Jamf Pro "
                + "logged in the last 30 days, by type and status, with waiting actions of "
                + "any age; counts only, no names. Off until switched on in Data Sources.",
            "Compliance Trend": "Historical band counts per snapshot date for the "
                + "primary configured baseline.",
            "Fleet Drift": "Macs that joined or left, changed macOS, or became or stopped being "
                + "stale since the last collect on an earlier day.",
            "Protect Plans": "Jamf Protect plans with log level, auto-update, and the "
                + "configurations each plan uses, then how many plans have no USB control set "
                + "and no prevent list.",
            "Protect Settings": "Jamf Protect's data forwarding destinations, data retention "
                + "periods and configuration freeze, as Protect reports them; not judged.",
            "Protect Threat Overview": "Jamf Protect alerts per Mac with type, severity, "
                + "status and analytics.",
            "Patch Summary Dashboard": "Fleet and patch overview from patch-status and "
                + "device-compliance.",
            "Patch Velocity": "How fast each patch title is adopted after its release.",
            "Patch Version History":
                "Each version's adoption while it was the latest, and days to 90% across titles.",
            "Device Security State": "Per-Mac FileVault, SIP, Gatekeeper and Firewall state.",
            "Mobile Supervision Status": "Supervised and unsupervised mobile devices per "
                + "device family.",
            "OS Currency": "Each Apple OS's latest release from SOFA, and how many devices "
                + "run it.",
            "EA Warnings": "Custom extension attributes that have no tab, and why.",
            ReportEngine.chartsSheetName: "Trend and distribution charts from the daily "
                + "summaries.",
        ]
    }

    // MARK: - Compliance Posture sheet

    /// Sheet 2: single-page exec summary — seven key metrics, RAG-coded, plus
    /// a top-20 non-compliant device table sorted by failure count descending.
    func writeCompliancePosture() throws {
        let ws = workbook.addSheet("Compliance Posture")
        let ts = ISO8601Time.string(now)
        let framework = config.compliance?.resolvedFramework ?? ""
        var row = ws.writeSheetHeader(title: t("Compliance Posture"),
                                      subtitle: Self.subtitleText(ruleDayNote, "Generated: \(ts)"),
                                      ncols: 3, scope: scopeNoteText)
        ws.setColumnWidth(0, 0, 36)
        ws.setColumnWidth(1, 1, 12)
        ws.setColumnWidth(2, 2, 10)

        // Security snapshot
        let securityData = (try? loadLatestJSON(names: ["security"])) as? [[String: Any]]
        let secSummary: [String: Any] = securityData?
            .first(where: { ($0["section"] as? String) == "summary" })?["data"]
            as? [String: Any] ?? [:]
        let basis = loadLatestTyped(names: ["security"], as: [SecurityReportItem].self)
            .flatMap { securityBasis(items: $0) }
        let totalDevices = basis?.total ?? asInt(secSummary["total_devices"]) ?? 0
        let fleet = basis?.shares

        // Through the fleet counts: "—" where no Mac reported the control.
        func onLabel(_ control: SecurityControl, _ reported: Int?) -> String {
            guard let fleet else { return percentLabel(reported, total: totalDevices) }
            return fleet.onCount(control, reported: reported)
                .map { percentLabel($0, total: totalDevices) } ?? "\u{2014}"
        }

        // Device compliance snapshot: nil when there is none, it is empty or it does not decode
        // (logged), so the stale count is not measured, not zero. A scope that leaves every Mac
        // out is a measured 0: the list is emptied after the check.
        let deviceCompRows = loadLatestTyped(
            names: Self.complianceKinds, as: [DeviceComplianceRow].self
        ).flatMap { $0.isEmpty ? nil : keptCompliance($0) }
        let deviceCompItems = deviceCompRows ?? []
        let staleCount = deviceCompRows.map { $0.filter(isStaleDevice).count }
        let managedCount = deviceCompItems.filter { $0.managed == true }.count
        let deviceTotal = deviceCompItems.count
        let compliancePct: Double = deviceTotal > 0
            ? Double(managedCount) / Double(deviceTotal) * 100 : 0
        // With the fleet scope on, the managed share is not computed: the Macs counted are
        // managed or unknown, so a percentage would read 100 by construction.
        let complianceRow: (label: String, value: String, pct: Double?, control: SecurityControl?) =
            macsLeftOut.map { ("Unmanaged Left Out", "\($0)", nil, nil) }
            ?? ("Device Compliance (managed %)",
                deviceTotal > 0 ? PercentFormat.whole.text(compliancePct) : "\u{2014}",
                deviceTotal > 0 ? compliancePct : nil, nil)

        // Patch compliance snapshot
        let patchPct = loadLatestTyped(
            names: ["patch-status", "patch_status"], as: [PatchStatusRow].self
        ).flatMap(PatchStatusService.fleetCompliancePct)

        // Metric rows: (label, rawValue, pctValue for RAG, security control the policy grades)
        let metrics: [(label: String, value: String, pct: Double?, control: SecurityControl?)] = [
            complianceRow,
            ("FileVault Encrypted",
             onLabel(.fileVault, asInt(secSummary["filevault_encrypted"])),
             nil, .fileVault),
            ("SIP Enabled",
             onLabel(.sip, asInt(secSummary["sip_enabled"])),
             nil, .sip),
            ("Firewall Enabled",
             onLabel(.firewall, asInt(secSummary["firewall_enabled"])),
             nil, .firewall),
            ("Gatekeeper Enabled",
             onLabel(.gatekeeper, asInt(secSummary["gatekeeper_enabled"])),
             nil, .gatekeeper),
            ("Patch Compliance (devices on latest)",
             patchPct.map { PercentFormat.whole.text($0) } ?? "\u{2014}",
             patchPct, nil),
            ("Stale Devices (>\(config.thresholds?.resolvedStaleDays ?? 30) days)",
             staleCount.map(String.init) ?? "\u{2014}",
             nil, nil),
        ]

        ws.write("Metric", row: row, col: 0, format: .header)
        ws.write("Value", row: row, col: 1, format: .header)
        ws.write("Status", row: row, col: 2, format: .header)
        row += 1

        var showsNotCounted = false
        for metric in metrics {
            let (statusLabel, statusFmt) = metric.control.map {
                securityRagStatus($0, fleet: fleet)
            } ?? ragStatus(pct: metric.pct)
            showsNotCounted = showsNotCounted || statusLabel == Self.notCountedStatus
            ws.write(metric.label, row: row, col: 0, format: .cell)
            ws.write(metric.value, row: row, col: 1, format: .cell)
            ws.write(statusLabel, row: row, col: 2, format: statusFmt)
            row += 1
        }
        row += 1

        // Compliance band legend
        ws.write("Compliance bands: GREEN \u{2265}95% \u{00B7} AMBER \u{2265}80% \u{00B7} RED <80%",
                 row: row, col: 0, format: .subtitle)
        row += 1
        // Under a policy the security rows are graded differently from the bands above.
        if !config.resolvedSecurityPolicy.gradesLikeTheDefault {
            ws.write("Security rows follow this workspace's security policy: they are graded on "
                     + "the Macs not failing, AMBER also covers warnings, and Not counted means "
                     + "the control is set to ignore, no Mac is left to grade or most Macs did "
                     + "not report it.",
                     row: row, col: 0, format: .subtitle)
            row += 1
        } else if showsNotCounted {
            ws.write("Not counted means no Mac is left to grade or most Macs did not report "
                     + "the control.", row: row, col: 0, format: .subtitle)
            row += 1
        }
        if let note = notReportedNote(fleet) {
            ws.write(note, row: row, col: 0, format: .subtitle)
            row += 1
        }
        // No framework chosen: leave the line blank, keeping the table on its usual row.
        if !framework.isEmpty {
            ws.write("Framework: \(framework)", row: row, col: 0, format: .subtitle)
        }
        row += 2
        writePostureDeviceTable(ws: ws, row: row, items: deviceCompItems)
    }

    /// Write the top-20 non-compliant / stale device table for Compliance Posture.
    private func writePostureDeviceTable(
        ws: Worksheet,
        row startRow: Int,
        items: [DeviceComplianceRow]
    ) {
        // Longest silence first; a Mac with no day count sorts last, then by name so the
        // order does not change from run to run.
        let worst = items
            .filter { isStaleDevice($0) || $0.managed == false }
            .sorted {
                let dA = $0.resolvedDaysSinceContact ?? -1
                let dB = $1.resolvedDaysSinceContact ?? -1
                if dA != dB { return dA > dB }
                return ($0.name ?? "", $0.serial ?? "") < ($1.name ?? "", $1.serial ?? "")
            }
            .prefix(20)

        guard !worst.isEmpty else { return }

        var row = startRow
        ws.write("Non-Compliant / Stale Devices (top 20)", row: row, col: 0, format: .header)
        row += 1
        let hdrs = ["Device Name", "Serial", "Days Since Check-in", "Stale", "Managed"]
        ws.setColumnWidth(3, 3, 10)
        ws.setColumnWidth(4, 4, 10)
        for (col, h) in hdrs.enumerated() { ws.write(h, row: row, col: col, format: .header) }
        row += 1
        for item in worst {
            let isStale = isStaleDevice(item)
            let fmt: CellFormat = isStale ? .yellow : .cell
            ws.write(item.name ?? "", row: row, col: 0, format: fmt)
            ws.write(item.serial ?? "", row: row, col: 1, format: fmt)
            if let days = item.resolvedDaysSinceContact {
                ws.write(days, row: row, col: 2, format: fmt)
            } else {
                ws.write("\u{2014}", row: row, col: 2, format: fmt)
            }
            ws.write(isStale ? "Yes" : "No", row: row, col: 3, format: fmt)
            ws.write(item.managed.map { $0 ? "Yes" : "No" } ?? "", row: row, col: 4, format: fmt)
            row += 1
        }
    }

    /// "Not reported: SIP 100, Gatekeeper 3" for the controls some Macs did not report, with
    /// what that means for the rows above; nil when every Mac reported every control.
    private func notReportedNote(_ fleet: SecurityFleetCounts?) -> String? {
        let parts = SecurityControl.allCases.compactMap { control -> String? in
            guard let n = fleet?.controls[control]?.notReported, n > 0 else { return nil }
            return "\(CompliancePostureService.label(control)) \(n)"
        }
        guard !parts.isEmpty else { return nil }
        return "Not reported: " + parts.joined(separator: ", ")
            + ". Macs whose value Jamf did not report are not counted as failing. The "
            + "percentages above still count every Mac."
    }

    /// A security row's status under the workspace's policy: not counted at `ignore`, with no
    /// Mac left to grade or when most Macs did not report the control (a share of the few that
    /// did is no call on the fleet, as in the HTML tiles), else graded on the share of Macs not
    /// failing the control, amber instead of green when some Macs only warn. A measured failure
    /// still grades red or amber over a few Macs.
    private func securityRagStatus(
        _ control: SecurityControl, fleet: SecurityFleetCounts?
    ) -> (String, CellFormat) {
        if config.resolvedSecurityPolicy.level(for: control) == .ignore {
            return (Self.notCountedStatus, .cell)
        }
        // Every Mac the hardware rule took out of FileVault's count, or that did not report the
        // control: none is left to grade. With no Mac in the report there is nothing to say.
        if let fleet, fleet.totalDevices > 0, fleet.controls[control] != nil,
           fleet.nonFailingPct(control) == nil {
            return (Self.notCountedStatus, .cell)
        }
        let status = ragStatus(pct: fleet?.nonFailingPct(control))
        guard status.0 == "GREEN" else { return status }
        if (fleet?.controls[control]?.warning ?? 0) > 0 { return ("AMBER", .yellow) }
        return fleet?.mostlyUnreported(control) == true ? (Self.notCountedStatus, .cell) : status
    }

    /// Return RAG (RED/AMBER/GREEN) label and cell format for a percentage.
    /// `nil` pct means the metric is a raw count — returns "—" with no colour.
    private func ragStatus(pct: Double?) -> (String, CellFormat) {
        guard let pct else { return ("\u{2014}", .cell) }
        if pct >= 95 { return ("GREEN", .green) }
        if pct >= 80 { return ("AMBER", .yellow) }
        return ("RED", .red)
    }

    // MARK: - JSON loading helpers

    /// Load the newest cached JSON file matching any of the candidate names under `dataDir`.
    // MARK: - Typed JSON loading
    //
    // Migration recipe for moving a sheet writer from [String: Any] to typed decoders:
    //
    //   1. Call `loadLatestTyped(names:as:)` in place of `loadLatestJSON(names:)`.
    //   2. Remove `as? [[String: Any]]` / `firstDict` casts — use struct fields directly.
    //   3. If a struct field is missing or has the wrong key, extend the type in
    //      JamfCLIDecoder.swift (add the field + CodingKey) rather than falling back.
    //   4. If the decode throws (malformed JSON), the method logs the error and returns nil;
    //      the caller should `guard let` and skip the sheet body — do NOT re-throw.
    //   5. Update or add a test in CoreDashboardSecurityTests.swift following the pattern
    //      established there.

    /// Locate the newest JSON snapshot for any of the given data-kind names and decode
    /// it as `T`. Returns nil when the file is absent, and when it is there and does not decode:
    /// that is recorded as a refusal of the kind (a `[warn]` line, the skip line of the sheet
    /// that asked, the report's list of what it left out), so no typed reader turns a damaged
    /// file into "no snapshot".
    ///
    /// This is the typed successor to `loadLatestJSON(names:)`. Prefer this for all new
    /// sheet writers. Existing writers will be migrated incrementally via the recipe above.
    ///
    /// `readOtherwise`: another reader takes the same file, so a failure here alone is not one.
    func loadLatestTyped<T: Decodable>(
        names: [String], as type: T.Type, readOtherwise: (Data) -> Bool = { _ in false }
    ) -> T? {
        let picked: (url: URL, data: Data)
        do {
            picked = try latestSnapshot(names: names)
        } catch {
            // No cached snapshot — normal on first run or missing collect step; skip silently.
            return nil
        }
        do {
            let value = try JSONDecoder().decode(
                type, from: ReportEngine.listBytes(picked.data, kinds: names))
            AttentionLog.noteReadable(names)
            return value
        } catch {
            if readOtherwise(picked.data) {
                AttentionLog.noteReadable(names)
                return nil
            }
            AppLogger.report.warning(
                "CoreDashboard: failed to decode \(names.first ?? "?") as \(String(describing: type)): \(error)"
            )
            BoundedFile.noteOtherRefusal(
                kind: Self.spelling(of: picked.url, in: names) ?? names.first ?? "?",
                reason: "not in the shape the report reads")
            return nil
        }
    }

    /// The `ea-results` rows of the newest snapshot. nil when there is none, and when its file is
    /// there and does not decode, which is recorded as a refusal as `loadLatestTyped` does.
    private func loadEAResultRows(names: [String]) throws -> [EAResultRow]? {
        let picked = try latestSnapshot(names: names)
        if let rows = EAResultRow.decodeNewest(picked.data).rows { return rows }
        BoundedFile.noteOtherRefusal(
            kind: Self.spelling(of: picked.url, in: names) ?? names.first ?? "?",
            reason: "not in the shape the report reads")
        return nil
    }

    /// Returns the raw `Data` of the newest JSON snapshot matching any of the given names.
    /// Throws `CoreDashboardError.noCachedData` when no matching file exists.
    /// When a sibling `manifest.json` lists this filename, verifies the file's
    /// SHA-256 matches the manifest entry. On mismatch, the verifier logs an
    /// `AppLogger` warning and this method returns the (possibly tampered)
    /// bytes — matches the Python "warn, don't abort" stance because per-sheet
    /// aborts here would bubble into `SheetSkippable` handling and just skip
    /// the sheet, not abort the run.
    ///
    /// **Strict-mode enforcement** (`jamf_cli.require_manifest: true`,
    /// PR-10 / threat-model T-11) happens upstream in
    /// `ReportEngine.preflightStrictManifestCheck` via
    /// `SnapshotManifest.scanWorkspace(dataDir:)`. If any snapshot is
    /// `.mismatch` or `.corrupt` at run start, the engine throws
    /// `ReportEngineError.snapshotIntegrityViolation` before any sheet
    /// writes begin. Closes the gap where the GUI's "Require snapshot
    /// manifest" toggle was a false promise (the original PR-10 only
    /// enforced strict mode through the Python CLI's `--strict-manifest`
    /// flag).
    private func loadLatestJSONData(names: [String]) throws -> Data {
        try latestSnapshot(names: names).data
    }

    /// The newest snapshot of `names`, read once per file: two alias lists that resolve to
    /// the same file share one read, one size-refusal record and one manifest check.
    private func latestSnapshot(names: [String]) throws -> (url: URL, data: Data) {
        let url: URL
        if let known = snapshotData.urls.withLock({ $0[names] }) {
            url = known
        } else {
            // One ordering rule for every reader: filename stamp first, manifest and
            // sync-conflict copies excluded.
            guard let newest = Self.newestSnapshot(names: names, dataDir: dataDir)
            else { throw CoreDashboardError.noCachedData(names: names) }
            snapshotData.urls.withLock { $0[names] = newest }
            url = newest
        }
        if let cached = snapshotData.data.withLock({ $0[url] }) { return (url, cached) }
        // A file that failed once fails again without a second read, warning or refusal record.
        if snapshotData.failed.withLock({ $0.contains(url) }) {
            throw CoreDashboardError.noCachedData(names: names)
        }
        #if DEBUG
        snapshotData.attempts.withLock { $0 += 1 }
        #endif
        // An unreadable newest file is "no snapshot" (logged by name), not a thrown I/O error.
        guard let data = BoundedFile.readNewestSnapshotLogged(url, kind: names, inside: dataDir)
        else {
            snapshotData.failed.withLock { $0.insert(url) }
            throw CoreDashboardError.noCachedData(names: names)
        }
        SnapshotManifest.verify(snapshot: url, data: data)
        snapshotData.data.withLock { $0[url] = data }
        return (url, data)
    }

    /// The day of the `device-compliance` file this run picked (`managementCompliance()` reads it),
    /// which its day counts are true on; nil with none or no date. The pick is the run's own, not
    /// a fresh listing, so the date is the one of the rows read.
    func managementComplianceDate() -> Date? {
        guard let url = (try? latestSnapshot(names: Self.complianceKinds))?.url else { return nil }
        return FileManager.snapshotDate(of: url, now: now)
    }

    /// The newest file of `names` is there but a read refused it, or a kind folder of `names` is
    /// a link, a plain file or cannot be listed (the picker then picks nothing). A sheet fed by a
    /// scan says so rather than leaving the tab out, which reads as a scan nobody collected.
    func newestSnapshotUnreadable(names: [String]) -> Bool {
        // The file this run picked, not a fresh listing: a newer file landing since would hide
        // the one that failed.
        guard let url = snapshotData.urls.withLock({ $0[names] }) else {
            return names.contains {
                FileManager.isUnreadableSnapshotFolder(
                    dataDir.appendingPathComponent($0, isDirectory: true))
            }
        }
        return snapshotData.failed.withLock { $0.contains(url) }
    }

    /// The day of the file this run read for `names` (its memoized pick); nil when it read none,
    /// or its read failed, so a caller that hands the rows on never dates them by a file it did
    /// not read.
    func newestSnapshotDay(names: [String]) -> Date? {
        guard let url = snapshotData.urls.withLock({ $0[names] }),
              !snapshotData.failed.withLock({ $0.contains(url) }) else { return nil }
        return FileManager.snapshotDate(of: url, now: now)
    }

    /// The newest computers snapshot was read and does not give a list of Macs: it holds `null`,
    /// is cut off, is not JSON, is an object with no `results`, or has entries that are not
    /// records. A damaged file whichever tabs the template holds: the scope, the dates, the score
    /// and the change counts read it as well, and each goes unknown without a line of its own.
    /// The failure the run reports for it, so the run is partial and the log says so. Nil when
    /// the list reads (`[]` is no Macs), when there is no file, when a read refused the file
    /// (past the size limit, a link, a folder: a refusal has its own record and the run stays
    /// as it is), and when `failures` already carries the same failure, as the Device Security
    /// State tab's does.
    ///
    /// The file is read whole through the logged reader, once per run: a tab that read it shares
    /// its bytes and its parse, and only a parse tells a cut-off file from a list.
    func damagedComputersFailure(alreadyNamed failures: [SheetFailure]) -> SheetFailure? {
        // A Protect-only workbook has no tab that reads the computers list; a leftover one is not
        // this run's data.
        guard !protectOnly else { return nil }
        guard let error = computersListError() else { return nil }
        guard !failures.contains(where: { $0.error == SheetRegistry.failureText(error) })
        else { return nil }
        var failure = SheetRegistry.failure(sheet: "Computers snapshot", error: error)
        failure.plain = error.englishDescription
        return failure
    }

    /// The HTML report asks this too, so both artifacts give one answer for one file.
    func computersListError() -> (any Error)? {
        let names = Self.computersKinds
        let unread = SnapshotUnreadableError(names: names)
        do {
            let object = try loadLatestJSON(names: names)
            return ReportEngine.snapshotRows(object: object, kinds: names) == nil ? unread : nil
        } catch let error as SnapshotHoldsNullError {
            return error
        } catch CoreDashboardError.noCachedData {
            // No file is not damage, and a refusal (past the size limit, a link, a folder) has its
            // own record in the log and the report: the run stays as it is for those.
            return nil
        } catch {
            return unread
        }
    }

    /// Every JSON file under `dataDir` that could be the snapshot of one of `names`: the
    /// kind's own directory, and flat `<name>_*.json` files beside it. The one listing the
    /// workbook, the HTML report and the daily summary choose a snapshot from.
    static func snapshotCandidates(names: [String], dataDir: URL) -> [URL] {
        snapshotListing(names: names, dataDir: dataDir).every
    }

    /// The spelling of `names` the app collects into now. The others are folders an earlier version
    /// or another tool left; the order of a reader's list does not say which is which.
    static func currentSpelling(of names: [String]) -> String? {
        names.first(where: ReportEngine.knownCollectKinds.contains) ?? names.first
    }

    /// The files today's pick is made from (`candidates`), every file there is, which the stale
    /// recount measures earlier days from (`every`), and the spellings whose folder is there and
    /// cannot be used: a link, a plain file, or one that cannot be listed. A folder that is not
    /// there is not one.
    /// `passedOver` is the part of `unusable` a pick may skip, with that spelling's own flat files
    /// (a folder it blocks would have been collected beside them): an entry at an old spelling
    /// that is a plain file, which hides no snapshot, or a link while the current spelling has a
    /// snapshot, since the app collects there. An entry at the current spelling never is: no
    /// collect can land, so an older file elsewhere is not today's.
    private static func snapshotListing(
        names: [String], dataDir: URL
    ) -> (candidates: [URL], every: [URL], unusable: [String], passedOver: Set<String>) {
        var candidates: [URL] = []
        var unusable: [String] = []
        let fm = FileManager.default
        // The data folder is listed once, not once per spelling.
        let flat = fm.fileExists(atPath: dataDir.path)
            ? (try? fm.contentsOfDirectory(
                at: dataDir,
                includingPropertiesForKeys: [.contentModificationDateKey],
                options: [.skipsHiddenFiles]))?
            .filter { $0.pathExtension.lowercased() == "json" } ?? []
            : []
        for name in names {
            let subdir = dataDir.appendingPathComponent(name, isDirectory: true)
            if let files = FileManager.snapshotFolderEntries(in: subdir) {
                candidates.append(
                    contentsOf: files.filter { $0.pathExtension.lowercased() == "json" })
            } else if FileManager.kindFolderProblem(subdir) != nil {
                unusable.append(name)
            }
            candidates.append(contentsOf: flat.filter { $0.lastPathComponent.hasPrefix(name + "_") })
        }
        var seen = Set<URL>()
        let every = candidates.filter { seen.insert($0).inserted }
        guard !unusable.isEmpty else { return (every, every, [], []) }
        let current = currentSpelling(of: names)
        let hasCurrent = FileManager.newestSnapshot(
            among: every.filter { spelling(of: $0, in: names) == current }) != nil
        let passedOver = Set(unusable.filter { name in
            guard name != current else { return false }
            let folder = dataDir.appendingPathComponent(name)
            return FileManager.isRegularFile(folder) || (hasCurrent && FileManager.isLink(folder))
        })
        // `computers_list_<stamp>.json` carries the prefix of `computers_` and of `computers_list_`,
        // so a skipped spelling's own flat files are dropped after every spelling has been listed.
        return (
            every.filter { !passedOver.contains(spelling(of: $0, in: names) ?? "") },
            every, unusable, passedOver)
    }

    /// The newest snapshot of `names` by the one ordering rule (filename stamp first, manifest
    /// and sync-conflict copies excluded), across every spelling and both layouts. An empty
    /// newest file is the answer: no reader skips it for an older one, so the workbook, the HTML
    /// report and the daily summary never read two different days of one report.
    ///
    /// A kind folder that is a link, a plain file or cannot be listed refuses the kind: nothing
    /// else stands in for it, neither an older flat file nor another spelling's file. The pick is
    /// nil and the kind is refused by name, so a section says it was not read, not that nothing
    /// was collected. The exception is a stray entry at an old spelling (`snapshotListing`'s
    /// `passedOver`): the pick skips it, and the log names it once.
    ///
    /// A recorded report run keeps its own refusals and skipped names, which it reads and
    /// prints (`BoundedFile.recordingRun`). Every other read shares one record, so a folder is
    /// logged once until a workspace switch clears it. A screen that says itself what it could
    /// not read passes `recording: false`.
    static func newestSnapshot(
        names: [String], dataDir: URL, recording: Bool = true
    ) -> URL? {
        let listing = snapshotListing(names: names, dataDir: dataDir)
        let pick = listing.unusable.count == listing.passedOver.count
            ? FileManager.newestSnapshot(among: listing.candidates) : nil
        guard recording else { return pick }
        // "Found none" only where the look was whole: a folder that cannot be used is not none.
        if pick == nil, listing.unusable.isEmpty { AttentionLog.noteNone(names, in: dataDir) }
        if let pick {
            for name in listing.passedOver.sorted() where BoundedFile.noteSkippedFolder(name) {
                AppLogger.event(
                    .collect, .notice,
                    "\(name): a link or plain file where an old spelling's snapshot folder would be "
                        + "is skipped; another spelling of the kind is read")
            }
            return pick
        }
        for name in listing.unusable {
            let isNew = BoundedFile.noteOtherRefusal(
                kind: name, reason: BoundedFile.folderNotUsedReason)
            if isNew {
                AppLogger.event(
                    .collect, .error,
                    "\(name): the snapshot folder is a link, a plain file or cannot be listed, "
                        + "so no snapshot of it is read")
            }
        }
        return nil
    }

    /// True when a folder a snapshot of `names` would be saved in is a link, a plain file or
    /// cannot be listed and `newestSnapshot` picks none, so the kind is there, not absent. A stray
    /// entry the pick passes over is not a kind left unread.
    static func hasUnusableSnapshotFolder(names: [String], dataDir: URL) -> Bool {
        let listing = snapshotListing(names: names, dataDir: dataDir)
        if listing.unusable.isEmpty { return false }
        return !(listing.unusable.count == listing.passedOver.count
            && FileManager.newestSnapshot(among: listing.candidates) != nil)
    }

    /// The newest `device-compliance` snapshot, whichever spelling it is saved under.
    static func newestComplianceSnapshot(dataDir: URL) -> URL? {
        newestSnapshot(names: complianceKinds, dataDir: dataDir)
    }

    /// The spelling in `names` that `url` is saved under, in its own folder or as a flat
    /// `<name>_*.json` file; nil when none. The longest name wins, so `computers_list_<stamp>`
    /// is `computers_list`, not `computers` (whose prefix `computers_` it also carries).
    static func spelling(of url: URL, in names: [String]) -> String? {
        names.filter {
            url.deletingLastPathComponent().lastPathComponent == $0
                || url.lastPathComponent.hasPrefix($0 + "_")
        }.max { $0.count < $1.count }
    }

    /// The parsed newest file of `names`, decoded once per file for the whole report. `accepts`
    /// is the shape the caller uses; with none it is a list of records, handed back as its rows,
    /// a `results` envelope too. Any other shape is recorded as not read, though the caller still
    /// gets the tree.
    func loadLatestJSON(names: [String], accepts: ((Any) -> Bool)? = nil) throws -> Any {
        let (url, data) = try latestSnapshot(names: names)
        // One lock for the lookup and the parse, so concurrent callers parse a file once.
        let parsed: Any? = snapshotData.parsed.withLock { cache in
            if let hit = cache[url] { return hit }
            #if DEBUG
            snapshotData.parses.withLock { $0 += 1 }
            #endif
            cache[url] = try? Self.parseSnapshot(data, kinds: names)
            return cache[url]
        }
        // Not cached: parse again so the caller gets the parser's own error. A file that read and
        // does not parse as a list is recorded as the HTML report's loader records it, so a run
        // of either artifact says the same file was not read and neither clears the other's item.
        let kind = Self.spelling(of: url, in: names) ?? names[0]
        do {
            let object = try parsed ?? Self.parseSnapshot(data, kinds: names)
            guard let accepts else {
                guard let rows = ReportEngine.recordRows(of: object) else {
                    BoundedFile.noteOtherRefusal(kind: kind, reason: BoundedFile.notAListReason)
                    return object
                }
                AttentionLog.noteReadable(names)
                return rows
            }
            if accepts(object) {
                AttentionLog.noteReadable(names)
            } else {
                BoundedFile.noteOtherRefusal(
                    kind: kind, reason: BoundedFile.unexpectedShapeReason)
            }
            return object
        } catch {
            BoundedFile.noteOtherRefusal(
                kind: kind,
                reason: error is SnapshotHoldsNullError
                    ? BoundedFile.nullListReason : BoundedFile.notAListReason)
            throw error
        }
    }

    /// A saved snapshot's tree. A `null` file reads as no rows, as `[]` does, except for a kind
    /// whose empty list is never `null` (`ReportEngine.emptyIsNeverNullKinds`): there it is the
    /// damaged file it is. It throws a `SnapshotHoldsNullError`, which is not `SheetSkippable`, so
    /// a sheet that does not catch it fails the sheet and the run is partial, as for any file that
    /// does not parse.
    private static func parseSnapshot(_ data: Data, kinds: [String]) throws -> Any {
        let object: Any
        do {
            object = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        } catch {
            // The parser's own message tells an admin nothing; the run reports the Mac list in the
            // same words (`damagedComputersFailure`), so a tab and the run name one file once.
            guard kinds.contains(where: Self.computersKinds.contains) else { throw error }
            throw SnapshotUnreadableError(names: kinds)
        }
        guard object is NSNull else { return object }
        guard !kinds.contains(where: ReportEngine.emptyIsNeverNullKinds.contains) else {
            throw SnapshotHoldsNullError(names: kinds)
        }
        return [Any]()
    }

    #if DEBUG
    /// Read attempts (failed ones too) and trees parsed so far, for the once-per-report tests.
    var snapshotLoadCounts: (reads: Int, parses: Int) {
        (snapshotData.attempts.withLock { $0 }, snapshotData.parses.withLock { $0 })
    }
    #endif

    /// The date of the newest file this run read for `names`, or of the newest on disk for a name
    /// it has not read; nil with neither. Used by `snapshotSubtitle` to surface the data age.
    func latestSnapshotDate(names: [String]) -> Date? {
        // The run's own picks: a file another Mac publishes after the rows were read would date
        // them as its own. One whose read failed gave no rows, so it dates nothing.
        let failed = snapshotData.failed.withLock { $0 }
        let picks = snapshotData.urls.withLock { urls in
            // The caller's own list first: another tab may have picked one spelling of it later.
            urls[names].map { [names: $0] }
                ?? urls.filter { !Set($0.key).isDisjoint(with: names) }
        }
        let unread = names.filter { name in !picks.keys.contains { $0.contains(name) } }
        // The file the sheet's rows came from (`newestSnapshot`, every spelling, both layouts),
        // by its filename stamp: the stamp is when the snapshot was collected; mtime is when the
        // sync provider last touched it. A "Data as of" caption reading the re-stamp, or an older
        // spelling's file, would contradict the sheet rendered right beside it.
        let newest = unread.isEmpty ? nil : Self.newestSnapshot(names: unread, dataDir: dataDir)
        return (picks.values.filter { !failed.contains($0) } + [newest].compactMap { $0 })
            .compactMap { FileManager.snapshotDate(of: $0) }.max()
    }

    /// Build a sheet subtitle that includes a "Data as of" clause when the
    /// snapshot was not collected on today's run (snapshot date != today).
    ///
    /// - Parameters:
    ///   - names: Snapshot kind names, passed directly to `latestSnapshotDate`.
    ///   - generated: The current run timestamp, typically from `ISO8601DateFormatter`.
    ///   - prefix: Optional label prefix to prepend (e.g. "Threshold: 30 days | ").
    /// - Returns: A subtitle string with an embedded data-age notice when the
    ///            snapshot predates the current run by at least one calendar day.
    func snapshotSubtitle(names: [String], generated: String, prefix: String = "") -> String {
        let base = "\(prefix.isEmpty ? "" : "\(prefix) | ")Generated: \(generated)"
        guard let snapDate = latestSnapshotDate(names: names) else { return base }
        let cal = Calendar.current
        guard !cal.isDateInToday(snapDate) else { return base }
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "yyyy-MM-dd"
        return "\(base) | Data as of: \(df.string(from: snapDate))"
    }

    // MARK: - Value coercions

    private func asBool(_ value: Any?) -> Bool? {
        switch value {
        case let b as Bool: return b
        case let n as Int: return n != 0
        case let s as String:
            switch s.lowercased() {
            case "true", "yes", "1": return true
            case "false", "no", "0": return false
            default: return nil
            }
        default: return nil
        }
    }

    private func firstDict(_ raw: Any) -> [String: Any] {
        if let arr = raw as? [[String: Any]], let first = arr.first { return first }
        if let dict = raw as? [String: Any] { return dict }
        return [:]
    }

    private func percentLabel(_ value: Int?, total: Int) -> String {
        guard let value, total > 0 else { return "\u{2014}" }
        let pct = Double(value) / Double(total) * 100
        return "\(value) (\(config.percentFormat.text(pct)))"
    }

    /// Green, yellow or red for a "93.3%" string jamf-cli wrote; a blank or unparseable one is
    /// neutral, since no figure is not a 0% result.
    private func colorForPctString(_ pct: String) -> CellFormat {
        let text = pct.replacingOccurrences(of: "%", with: "").trimmingCharacters(in: .whitespaces)
        guard let num = Double(text) else { return .cell }
        return Self.colorForPct(num)
    }

    /// From the raw share, never the printed one, so rounding cannot move a colour band.
    static func colorForPct(_ num: Double) -> CellFormat {
        guard num.isFinite else { return .cell }
        if num >= 95 { return .green }
        if num >= 80 { return .yellow }
        return .red
    }

    // MARK: - mSCP Compliance sheet
    // Source: `ea-results` snapshots + `compliance.baselines` config.

    /// Per-baseline band-distribution table.
    ///
    /// One block per configured baseline. Each block shows a header row (total
    /// systems / devices-evaluated / compliance % / rule count if configured)
    /// followed by six band rows (No Data → High) with Count and Percent columns.
    /// Skips when no baseline is configured or no ea-results snapshot is available.
    /// Why a compliance tab has nothing to show: the snapshot is absent or was refused, or it
    /// is there and holds no value for the configured baselines. The second is not "no
    /// snapshot found".
    private func noBaselineValues() -> CoreDashboardError {
        guard (try? loadLatestJSONData(names: ["ea-results"])) != nil else {
            return .noCachedData(names: ["ea-results"])
        }
        return .nothingToShow(
            "the ea-results snapshot has no values for the configured compliance baselines")
    }

    func writeMSCPCompliance() throws {
        let baselines = config.compliance?.resolvedBaselines ?? []
        guard !baselines.isEmpty else {
            throw CoreDashboardError.noCachedData(names: ["ea-results (no baselines configured)"])
        }

        // decodeSnapshot, like every other ea-results reader: an envelope or a
        // truncated snapshot still yields its rows instead of an empty sheet.
        guard let eaRows = try? loadEAResultRows(names: ["ea-results"]), !eaRows.isEmpty
        else {
            throw CoreDashboardError.noCachedData(names: ["ea-results"])
        }

        let results = MSCPComplianceService.evaluate(rows: eaRows, baselines: baselines)
        let hasAnyData = results.contains { $0.devicesWithData > 0 }
        guard hasAnyData else { throw noBaselineValues() }

        let ws = workbook.addSheet("mSCP Compliance")
        let ts = ISO8601Time.string(now)
        var row = ws.writeSheetHeader(
            title: t("mSCP Compliance"),
            subtitle: BoundedFile.withPartialNote("Generated: \(ts)", kind: "ea-results"),
            ncols: 3
        )
        ws.setColumnWidth(0, 0, 24)
        ws.setColumnWidth(1, 1, 10)
        ws.setColumnWidth(2, 2, 10)

        for result in results {
            writeMSCPBaselineBlock(ws: ws, row: &row, result: result)
            row += 1
        }
    }

    /// Write one baseline block (header + 6 band rows) into `ws` at `row`.
    private func writeMSCPBaselineBlock(
        ws: Worksheet,
        row: inout Int,
        result: MSCPComplianceService.BaselineResult
    ) {
        // Baseline header — name from config (not from user data in the snapshot).
        ws.write(result.name, row: row, col: 0, format: .header)
        row += 1

        // Summary row: total / evaluated / compliance % / rule count
        let compliancePctStr: String
        if let pct = result.compliancePct {
            compliancePctStr = config.percentFormat.text(pct)
        } else {
            compliancePctStr = "\u{2014}"
        }
        let summaryPairs: [(String, String)] = [
            ("Total Systems", "\(result.totalDevices)"),
            ("Devices Evaluated", "\(result.devicesWithData)"),
            ("Compliance %", compliancePctStr),
        ]
        for (label, value) in summaryPairs {
            ws.write(label, row: row, col: 0, format: .cell)
            ws.write(value, row: row, col: 1, format: .cell)
            row += 1
        }

        // Band distribution header
        ws.write("Band", row: row, col: 0, format: .header)
        ws.write("Count", row: row, col: 1, format: .header)
        ws.write("Percent", row: row, col: 2, format: .header)
        row += 1

        // No Data row first (spec: No Data → Pass → Low → Med-Low → Medium → High).
        let total = result.totalDevices
        let noDataPct = total > 0 ? Double(result.noDataCount) / Double(total) * 100 : 0
        ws.write("No Data", row: row, col: 0, format: .cell)
        ws.write(result.noDataCount, row: row, col: 1, format: .cell)
        ws.write(config.percentFormat.text(noDataPct), row: row, col: 2, format: .cell)
        row += 1

        // bands is in Band.allCases order: pass, low, medLow, medium, high, noData
        // (noData is the last element but we rendered it first, so skip index 5).
        let bandLabels = ["Pass (0)", "Low (1\u{2013}10)", "Med-Low (11\u{2013}30)",
                          "Medium (31\u{2013}50)", "High (>50)"]
        let bandFormats: [CellFormat] = [.green, .cell, .yellow, .yellow, .red]
        let nonNoDataBands = result.bands.filter { $0.label != "No Data" }
        for (idx, band) in nonNoDataBands.enumerated() {
            let label = idx < bandLabels.count ? bandLabels[idx] : band.label
            let fmt = idx < bandFormats.count ? bandFormats[idx] : .cell
            ws.write(label, row: row, col: 0, format: fmt)
            ws.write(band.count, row: row, col: 1, format: fmt)
            ws.write(config.percentFormat.text(band.pct), row: row, col: 2, format: fmt)
            row += 1
        }
    }

    // MARK: - Compliance Trend sheet
    // Source: dated `ea-results` snapshots under dataDir.

    /// Historical band counts per snapshot date for the primary configured baseline.
    ///
    /// Uses `MSCPChartDataBuilder.buildSeries` against the `ea-results/` subdir of
    /// `dataDir`. Summaries are not loaded here (CoreDashboard has no profile/path
    /// to the summaries dir); the builder's ea-results source provides full fidelity.
    /// Skips when no baseline is configured or fewer than one dated snapshot exists.
    func writeComplianceTrend() throws {
        let baselines = config.compliance?.resolvedBaselines ?? []
        guard !baselines.isEmpty else {
            throw CoreDashboardError.noCachedData(names: ["ea-results (no baselines configured)"])
        }

        guard let primary = baselines.first else {
            throw CoreDashboardError.noCachedData(names: ["ea-results"])
        }

        // buildSeries reads ea-results/ under dataDir; pass summaries:[] since
        // CoreDashboard has no access to the profile's summaries directory.
        let points = MSCPChartDataBuilder.buildSeries(
            baseline: primary,
            dataDir: dataDir,
            summaries: []
        )
        guard !points.isEmpty else { throw noBaselineValues() }

        let ws = workbook.addSheet("Compliance Trend")
        let ts = ISO8601Time.string(now)
        // As the Charts tab's footnote: a salvaged day counts only the rows before the cut.
        let cutOff = points.contains(where: \.isSalvaged)
            ? "; some days are from a cut-off file and count only the rows read" : ""
        var row = ws.writeSheetHeader(
            title: t("Compliance Trend — \(primary.name)"),
            subtitle: "Generated: \(ts)\(cutOff)", ncols: 7
        )
        ws.setColumnWidth(0, 0, 14)
        ws.setColumnWidth(1, 6, 12)

        let headers = ["Date", "Pass (0)", "Low (1\u{2013}10)", "Med-Low (11\u{2013}30)",
                       "Medium (31\u{2013}50)", "High (>50)", "Total"]
        for (col, header) in headers.enumerated() {
            ws.write(header, row: row, col: col, format: .header)
        }
        row += 1

        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd"
        df.locale = Locale(identifier: "en_US_POSIX")

        for point in points {
            let counts = point.counts
            let total = counts.pass + counts.low + counts.medLow
                + counts.medium + counts.high + counts.noData
            ws.write(df.string(from: point.date), row: row, col: 0, format: .cell)
            ws.write(counts.pass,   row: row, col: 1, format: .cell)
            ws.write(counts.low,    row: row, col: 2, format: .cell)
            ws.write(counts.medLow, row: row, col: 3, format: .cell)
            ws.write(counts.medium, row: row, col: 4, format: .cell)
            ws.write(counts.high,   row: row, col: 5, format: .cell)
            ws.write(total,         row: row, col: 6, format: .cell)
            row += 1
        }
    }
}

// MARK: - CoreDashboard errors

enum CoreDashboardError: Error, LocalizedError, SheetSkippable {
    case noCachedData(names: [String])
    case protectDisabled
    /// No server-health source has landed, so the tab would hold only refusals.
    case noServerHealthData
    /// The snapshot was read and holds nothing this tab can use; the text says what.
    case nothingToShow(String)

    var errorDescription: String? { skipReason }

    var skipReason: String {
        switch self {
        case .nothingToShow(let reason):
            return reason
        case .protectDisabled:
            return "protect.enabled is off"
        case .noServerHealthData:
            return "No server-health source has been collected for this server"
        case .noCachedData(let names):
            if let refusal = BoundedFile.refusalSentence(forAnyOf: names) {
                return "\(refusal); left out"
            }
            return "No cached jamf-cli snapshot found for: \(names.joined(separator: ", "))"
        }
    }
}

/// The newest snapshot of a kind whose empty list is `[]` holds `null`: a damaged file. Not a
/// `CoreDashboardError`, which is `SheetSkippable`: a skipped sheet is an info line, and this
/// is a failure to say.
struct SnapshotHoldsNullError: Error, LocalizedError, LeavesNoteTab {
    let names: [String]
    var errorDescription: String? {
        "The newest \(names.first ?? "?") snapshot holds null instead of a list"
    }
}

/// The newest snapshot of the Mac list was read and does not give a list: cut off, not JSON, or
/// not a list of records. A failure to say, as `SnapshotHoldsNullError` is, not `SheetSkippable`.
struct SnapshotUnreadableError: Error, LocalizedError {
    let names: [String]
    var errorDescription: String? {
        "The newest \(names.first ?? "?") snapshot could not be read as a list"
    }
}

/// A failure scan whose tab says it could not be read: thrown after the tab is written, so the
/// sheet counts as failed and the run is partial, as for a School list that is no list
/// (`SchoolListUnreadable`). Not `SheetSkippable`, which would leave the run clean.
struct UnreadableScanError: Error, LocalizedError, LeavesNoteTab {
    let names: [String]
    var errorDescription: String? {
        "The newest \(names.first ?? "?") scan could not be read"
    }
}

// MARK: - OnceCache

/// The hardware index and the computers' dates read and parse the `computers` snapshot, so a
/// dashboard builds each once however many sheets grade by it.
private final class SnapshotDataCache: Sendable {
    /// The file each alias list resolved to; the bytes and the parsed tree are keyed by file.
    let urls = Mutex<[[String]: URL]>([:])
    let data = Mutex<[URL: Data]>([:])
    let parsed = Mutex<[URL: Any]>([:])
    /// Files that could not be read, so a bad file is read and warned about once per report.
    let failed = Mutex<Set<URL>>([])
    #if DEBUG
    let attempts = Mutex<Int>(0)
    let parses = Mutex<Int>(0)
    #endif
}

private final class OnceCache<Value: Sendable>: Sendable {
    private let stored = Mutex<Value?>(nil)

    /// What `value` built; nil when nothing has asked yet.
    var built: Value? { stored.withLock { $0 } }

    /// `make` runs under the lock, so concurrent callers build the value once.
    func value(_ make: () -> Value) -> Value {
        stored.withLock { stored in
            if let stored { return stored }
            let made = make()
            stored = made
            return made
        }
    }
}
