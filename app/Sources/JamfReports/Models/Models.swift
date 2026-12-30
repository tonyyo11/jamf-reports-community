import Foundation

// MARK: - Report output types

/// The set of report formats the unified Generate sheet can produce.
enum GenerateOutputType: String, CaseIterable, Hashable, Sendable {
    case xlsx = "XLSX"
    case html = "HTML"
    case pdf  = "PDF"
    case csv  = "CSV"
    /// One CSV per workbook tab, beside the workbook; the workbook is written with it.
    case csvFolder = "CSV folder"

    var description: String {
        switch self {
        case .xlsx: L("Full data, all sheets")
        case .html: L("Executive summary, browser")
        case .pdf:  L("Paginated audit artifact")
        case .csv:  L("Wide inventory export")
        case .csvFolder: L("One CSV per tab, with the workbook")
        }
    }

    var icon: String {
        switch self {
        case .xlsx: "tablecells"
        case .html: "safari"
        case .pdf:  "doc.richtext"
        case .csv:  "doc.plaintext"
        case .csvFolder: "folder"
        }
    }
}

// MARK: - Workspace / org

struct Org: Sendable {
    let name: String
    let short: String
    let jamfURL: String
    let profile: String
    let apiClient: String
}

// MARK: - API scope

/// Tracks the privilege level granted to this profile's API client.
/// Defaults to `.limited` until the admin explicitly elevates the profile.
/// Gating destructive operations on this value is deferred to W22+.
enum APIScope: String, Codable, CaseIterable, Sendable {
    case fullAdmin
    case limited

    var displayName: String {
        switch self {
        case .fullAdmin: L("Full Admin")
        case .limited:   L("Limited")
        }
    }
}

// MARK: - jamf-cli profile

struct JamfCLIProfile: Identifiable, Sendable {
    enum Status: String, Sendable { case ok, idle, error }
    var id: String { name }
    let name: String
    let url: String
    let schedules: Int
    let status: Status
    /// What jamf-cli reports, for display; compare through `auth`.
    var authMethod: String = ""
    var isDefault: Bool = false
    var product: JamfCLIProduct = .unknown
    /// For an `auth-method: platform` profile; nil for every other.
    var platformLevel: PlatformScopeLevel?
    /// Why the app cannot use this profile (`status == .error`); nil for a usable one.
    var unusableReason: String?

    /// The typed auth method; nil for an unusable profile or when jamf-cli reported none.
    var auth: JamfCLIAuthMethod? {
        unusableReason == nil ? JamfCLIAuthMethod(raw: authMethod) : nil
    }

    /// An organization-level integration reaches only Jamf Account, so it cannot report.
    var isOrganizationLevel: Bool { platformLevel == .organization }
}

// MARK: - Schedules

// MARK: - Multi-profile target

struct MultiTarget: Sendable, Equatable {
    enum Scope: Sendable, Equatable {
        case all
        case filter(String)
        case list([String])
    }

    let scope: Scope
    var sequential: Bool = false

    var cliFlags: [String] {
        switch scope {
        case .all:           return []
        case .filter(let g): return ["--filter", g]
        case .list(let ps):  return ["--profiles", ps.joined(separator: ",")]
        }
    }

    var displayLabel: String {
        switch scope {
        case .all:           return L("All profiles")
        case .filter(let g): return "~\(g)"
        case .list(let ps):  return (ps.count == 1 ? L("\(ps.count) profile") : L("\(ps.count) profiles"))
        }
    }

    /// Profile names embedded in the target. Used by CLIBridge.runMulti to
    /// re-validate against `ProfileService.isValid` before invoking jamf-cli
    /// (B-02 defense-in-depth).
    var allProfileNames: [String] {
        switch scope {
        case .all, .filter:  return []
        case .list(let ps):  return ps
        }
    }
}

// MARK: - Schedule

struct Schedule: Identifiable, Sendable {
    enum RunMode: String, Sendable, CaseIterable, Identifiable {
        case snapshotOnly  = "snapshot-only"
        case jamfCLIOnly   = "jamf-cli-only"
        case jamfCLIFull   = "jamf-cli-full"
        /// v2.2.0: scheduled `jamf-cli pro backup` — exports configuration
        /// objects into the workspace's backups/ folder. No collect, no report.
        case backup        = "backup"
        var id: String { rawValue }

        /// The mode 2.11 retired. Anything that reads a stored or typed mode goes through
        /// `init?(stored:)`, so such a schedule keeps collecting as `jamf-cli-full`; a fall to
        /// the `jamf-cli-only` default would stop it collecting without a word.
        static let retiredCSVAssistedRaw = "csv-assisted"

        init?(stored raw: String) {
            self.init(rawValue: raw == Self.retiredCSVAssistedRaw ? Self.jamfCLIFull.rawValue : raw)
        }

        var displayTitle: String {
            switch self {
            case .snapshotOnly: L("Refresh data only")
            case .jamfCLIOnly: L("Generate from cached data")
            case .jamfCLIFull: L("Refresh + Generate")
            case .backup: L("Configuration Backup")
            }
        }

        var displayDescription: String {
            switch self {
            case .snapshotOnly:
                L("Runs jamf-cli pro collect, archives JSON snapshots, and updates the Trends summary. Does NOT generate a workbook. Use this when you want fresh data for trend tracking but don't need a report delivered.")
            case .jamfCLIOnly:
                L("Generates a workbook from the latest cached jamf-cli data. Does NOT collect fresh data first. Use this for a fast re-render after a recent collect — for example, after editing config.yaml or templates.")
            case .jamfCLIFull:
                L("Runs collect to refresh jamf-cli data, then generates a workbook. Use this for a self-contained scheduled run.")
            case .backup:
                L("Runs jamf-cli pro backup to export Jamf Pro configuration objects (policies, profiles, scripts, groups) into the workspace's backups folder. Keeps the last 10 scheduled backups, and up to 10 more without a Jamf Pro part. No data collection, no report.")
            }
        }

        /// Default `CollectionTier` set for this mode (PR-23 T-17, ADR
        /// mode → tier-set table). `snapshot-only` narrows to Refresh —
        /// it's the cheap-KPI schedule. The two generate modes default to
        /// all tiers because the workbook needs every data source. The
        /// user can override per-schedule in the form.
        ///
        /// `jamf-cli-only` does not collect at all, so its tier set is
        /// moot — it returns all tiers as a harmless default; the form
        /// hides the tier picker for this mode. `backup` never collects;
        /// its empty tier set keeps the tier picker hidden too.
        var defaultTiers: Set<CollectionTier> {
            switch self {
            case .snapshotOnly:
                return [.refresh]
            case .jamfCLIOnly, .jamfCLIFull:
                return Set(CollectionTier.allCases)
            case .backup:
                return []
            }
        }

        /// Whether a scheduled run of this mode forces the collect. Only `jamf-cli-full` on a
        /// Jamf School workspace: its workbook must come from data collected in the run, not
        /// held back by School's 12 h cadence. Jamf Pro keeps its once-a-day guard and the
        /// shared-workspace freshness check, which `force` would also bypass.
        func forcesCollect(for product: ProfileProductType) -> Bool {
            self == .jamfCLIFull && product == .jamfSchool
        }

        /// Whether this mode may CATCH UP a fire it missed (`TickScheduler.due`).
        ///
        /// The collect modes (which gather jamf-cli data) run however late so a
        /// Mac that was asleep or logged out at the scheduled time catches up its
        /// missed collection on the next wake. This is safe because
        /// `ReportEngine.collect` is idempotent per its cadence — a non-forced
        /// collect skips every kind that isn't due, so repeated logins on the
        /// same day do no redundant work; only a genuinely-missed collect runs.
        ///
        /// `jamf-cli-only` (re-render from cache) and `backup` return false —
        /// regenerating a workbook or cutting a `pro backup` hours late is pure
        /// churn with no freshness benefit, so they run only within
        /// `TickScheduler.nonCatchUpWindow` of the fire; a missed one simply runs
        /// on its next scheduled fire.
        var runsAtLoad: Bool {
            switch self {
            case .snapshotOnly, .jamfCLIFull: true
            case .jamfCLIOnly, .backup: false
            }
        }
    }
    enum LastStatus: String, Sendable, CaseIterable {
        case ok, warn, fail, partial
        /// A collect that stopped at its budget today and is being continued (split collect).
        case inProgress

        /// VoiceOver label for a status pill describing the last run outcome.
        var accessibilityLabel: String {
            switch self {
            case .ok:      L("Last run status: OK")
            case .warn:    L("Last run status: Warning")
            case .fail:    L("Last run status: Failed")
            case .partial: L("Last run status: Partial")
            case .inProgress: L("Last run status: In progress")
            }
        }
    }

    /// VoiceOver label for this schedule's last-run status pill.
    var accessibilityStatusLabel: String { lastStatus.accessibilityLabel }

    var id: String { launchAgentLabel ?? "\(profile)/\(name)" }
    var name: String
    var profile: String
    var schedule: String
    var cadence: String
    var mode: RunMode
    var next: String
    var last: String
    var lastStatus: LastStatus
    var artifacts: [String]
    var enabled: Bool
    var launchAgentLabel: String? = nil
    /// The times `next` and `last` show as text, which the Next Run and Last Run columns sort by.
    /// Nil where the text is a dash: a schedule not enabled, or never run.
    var nextDate: Date? = nil
    var lastDate: Date? = nil
    var multiTarget: MultiTarget? = nil
    /// Which `CollectionTier`s this schedule's collect step fetches (PR-23
    /// T-17). `nil` means "not specified" — legacy plists written before
    /// PR-23 omit the `--tiers` flag, and `HeadlessRun.swift` defaults a missing
    /// value to all tiers so their behavior is unchanged.
    var tiers: Set<CollectionTier>? = nil
    /// Profiles excluded from a multi-profile (`--all-profiles`) run, so the
    /// managed freshness/scan agents can skip a dummy/test tenant. Empty/nil
    /// → none excluded (run-time discovery picks up every profile). Ignored
    /// for single-profile schedules.
    var excludedProfiles: [String]? = nil
    /// The schedule was stored or typed as the retired `csv-assisted`; its run logs that it ran
    /// as `jamf-cli-full`.
    var retiredCSVAssisted = false

    var isMulti: Bool { multiTarget != nil }
    /// Whether this Mac runs it for `profile`: its own, or an all-profiles or listed one that does
    /// not exclude it. False for one scoped by a group filter, whose members are not known here.
    func runs(for profile: String) -> Bool {
        enabled && launchAgentLabel != nil && covers(profile)
    }
    /// Whether its scope is known to hold `profile`, turned on or not. Not for a filter, whose
    /// members are not known here: this answer can stand for a consent (`ProBackup`).
    func covers(_ profile: String) -> Bool {
        guard let scope = multiTarget?.scope else { return self.profile == profile }
        if excludedProfiles?.contains(profile) == true { return false }
        switch scope {
        case .all: return true
        case .list(let names): return names.contains(profile)
        case .filter: return false
        }
    }
    var profileDisplayLabel: String { multiTarget?.displayLabel ?? profile }
}

// MARK: - OS distribution

struct OSDistribution: Identifiable, Sendable {
    var id: String { version }
    let version: String
    let count: Int
    let pct: Double
    let colorHex: UInt32
    let current: Bool
    /// The release the row counts ("15.4", `OSVersionName.normalized`), for its Devices link;
    /// nil for a pooled "Other" row, which opens nothing.
    var release: String? = nil
}

// MARK: - Security agents

struct SecurityAgent: Identifiable, Sendable {
    enum Trend: String, Sendable { case up, flat, down }
    var id: String { name }
    let name: String
    /// `name` and `column` come from config.yaml, so a screen shows them capped and cleaned like
    /// any file text; `name` stays as written for identity.
    var displayName: String { shownName ?? ConfigSchema.displayText(name) }
    var displayColumn: String { ConfigSchema.displayText(column) }
    let installed: Int
    let pct: Double
    let column: String
    /// Direction of the agent's coverage over the summary series; nil when no series exists
    /// to say (only the first configured agent's coverage is recorded day by day).
    let trend: Trend?
    /// The name numbered against the other agents' (`MetricLabelInputs.agentLabels`), so two
    /// names that read alike once cut are two different cards; nil shows `name` cut and cleaned.
    var shownName: String? = nil

    /// Below 80% an agent is at risk: its bar reads warn and its card says so in words.
    /// One rule for both, so the bar and the flag agree; no config key sets it.
    static let atRiskBelow: Double = 80
    var isAtRisk: Bool { pct < Self.atRiskBelow }

    /// The coverage as the Overview prints it beside `atRiskBelow`: one more decimal when
    /// rounding would land on the line the card compares it with (79.6 never reads "80%").
    func coverageText(_ format: PercentFormat) -> String {
        format.text(pct, beside: Self.atRiskBelow)
    }

    /// `coverageText` without the sign, for a spoken label that adds "%".
    func coverageNumberText(_ format: PercentFormat) -> String {
        format.numberText(pct, beside: Self.atRiskBelow)
    }
}

// MARK: - Compliance bands

struct ComplianceBand: Identifiable, Sendable {
    var id: String { label }
    let label: String
    let range: String
    let count: Int
    let pct: Double
    let colorHex: UInt32
}

// MARK: - Top failing rules

struct FailingRule: Identifiable, Sendable {
    var id: String { ruleID }
    let ruleID: String
    let fails: Int
    let baseline: String
}

// MARK: - Reports

struct Report: Identifiable, Sendable, Equatable {
    var id: String { name }
    let name: String
    let size: String
    let date: String
    /// What the file is ("Workbook"), then " · " and the schedule that wrote it when a
    /// schedule's status file names this file (`ReportLibrary.sourceLabel`).
    let source: String
    let sheets: Int
    /// Device count from the matching summary.json. Nil when the summary is absent, the
    /// filename carries no date, totalDevices is non-numeric, or a later collect rewrote the
    /// summary after the workbook (`ReportLibrary.deviceCount`).
    let devices: Int?
    /// The file's size and modified time, which the Size and Generated columns sort by (their
    /// text is for reading). Nil when the listing did not read them.
    var bytes: Int64? = nil
    var modified: Date? = nil

    /// Only a workbook has sheets; html, pdf and csv reports carry a 0 that is not a count.
    var hasSheets: Bool { URL(fileURLWithPath: name).pathExtension.lowercased() == "xlsx" }

    /// The Sheets column's text: the count for a workbook, a dash for any other format.
    var sheetsLabel: String { hasSheets ? "\(sheets)" : "—" }

    /// VoiceOver label for a report row.
    var accessibilityLabel: String {
        let sheetText = hasSheets ? (sheets == 1 ? L("\(sheets) sheet, ") : L("\(sheets) sheets, ")) : ""
        return "\(name), \(sheetText)\(size)"
    }
}

struct BackupRecord: Identifiable, Sendable, Hashable {
    var id: String { name }
    let name: String
    let label: String
    let created: Date
    let sizeBytes: Int64
    let fileCount: Int
    let url: URL
    /// The Jamf Protect part, when the backup's manifest records one.
    var protect: BackupProductResult?
    /// The Jamf Pro part failed, so the folder holds only what Jamf Protect exported.
    var proFailed = false
    /// The Jamf Pro part was skipped: the workspace is on storage other Macs reach and the
    /// operator has not allowed Jamf Pro backups there.
    var proSkipped = false
    /// A Jamf School workspace's backup: Jamf Protect alone, as there is no Jamf Pro part.
    var noJamfPro = false
    /// Why a folder is listed and is never the latest backup: a clock that was wrong dated it
    /// ahead, no run finished it, or its manifest is there and does not read, which does not say
    /// whether one did.
    enum NotCurrent: Sendable { case datedAhead, unfinished, recordUnread }
    var notCurrent: NotCurrent?

    /// A finished backup whose date has come.
    var isCurrent: Bool { notCurrent == nil }

    /// Why it is not the latest one and sorts last, in words; nil for a current backup.
    var notCurrentNote: String? {
        switch notCurrent {
        case .datedAhead: L("Dated in the future")
        case .unfinished: L("Not finished")
        case .recordUnread: L("Its record file could not be read")
        case nil: nil
        }
    }

    /// The lines under its name in the table: why it sorts last, and what became of its Jamf Pro
    /// part. One does not stand for the other.
    var rowNotes: [String] {
        let pro: String? = proFailed ? L("Jamf Pro part failed: Jamf Protect only")
            : proSkipped && !noJamfPro ? L("Jamf Pro part skipped") : nil
        return [notCurrentNote, pro].compactMap { $0 }
    }

    /// Scheduled and command-line backups, which share a label prefix, have a run record. One
    /// made with New Backup has none.
    var isInRunHistory: Bool { BackupMaintenance.isScheduledLabel(label) }

    var hasProtectErrorInRunHistory: Bool { protect?.isIncomplete == true && isInRunHistory }

    /// What the screen says when this is the latest backup and its Jamf Pro part is missing, and
    /// where to read why; nil when it is not, or never was to be there.
    var missingProNote: String? {
        if proFailed {
            return isInRunHistory
                ? L("The latest backup's Jamf Pro part failed, so it holds only what Jamf Protect exported. Run History has the error; Diff compares Jamf Pro backups and skips this one.")
                : L("The latest backup's Jamf Pro part failed, so it holds only what Jamf Protect exported. The error was shown under Backup output; if it is gone, try again with New Backup. Diff compares Jamf Pro backups and skips this one.")
        }
        guard proSkipped, !noJamfPro else { return nil }
        return isInRunHistory
            ? L("The latest backup has no Jamf Pro part: it was skipped. Run History has the reason; Diff compares Jamf Pro backups and skips this one.")
            : L("The latest backup has no Jamf Pro part: it was skipped. manifest.json in the backup's folder gives the reason; Diff compares Jamf Pro backups and skips this one.")
    }

    /// The newest finished backup of `backups`, which come newest first; nil when none is.
    static func latest(of backups: [BackupRecord]) -> BackupRecord? {
        backups.first { $0.isCurrent }
    }

    /// What "Diff Latest" compares with: the newest finished backup that has files. An empty one
    /// would make every diff meaningless.
    static func diffTarget(of backups: [BackupRecord]) -> BackupRecord? {
        backups.first { $0.isCurrent && !$0.isEmpty }
    }

    var createdLabel: String { FileDisplay.shortDate(created) }
    var sizeLabel: String { FileDisplay.size(sizeBytes) }

    /// A backup with no files: an interrupted run, or one whose contents were cleared.
    var isEmpty: Bool { fileCount == 0 }

    /// The backup holds no Jamf Pro files, so a diff has nothing to read.
    var lacksJamfPro: Bool { proFailed || proSkipped }

    /// The backup holds Jamf Protect objects, which a diff does not compare.
    var includesProtectFiles: Bool { (protect?.objectTotal ?? 0) > 0 }

    /// A diff compares the contents of two backups, so both need files and they must differ.
    static func canDiff(_ backup: BackupRecord, against other: BackupRecord?) -> Bool {
        guard let other, !backup.lacksJamfPro, !other.lacksJamfPro else { return false }
        return backup.id != other.id && !backup.isEmpty && !other.isEmpty
    }

    /// When a backup was made. The manifest's `created_at` is exact; without one (an empty or
    /// older backup) the date in the folder name is, and the folder's modification date is the
    /// last resort, because a clean-up or a copy resets it to the day it happened.
    static func created(manifest: Date?, name: String, modified: Date?) -> Date {
        manifest ?? dateInName(name) ?? modified ?? .distantPast
    }

    /// The date in a backup folder's name: `yyyyMMdd'T'HHmmss` in UTC as `CLIBridge.backup`
    /// writes it (`-2` follows a repeat within one second), or `backup_yyyyMMdd_HHmmss` in local
    /// time as the older tool wrote it. Nil for any other name.
    static func dateInName(_ name: String) -> Date? {
        guard let match = name.wholeMatch(
            of: #/(backup_)?(\d{8})[T_](\d{6})(?:-\d+)?/#) else { return nil }
        let formatter = match.output.1 == nil ? utcNameFormatter : localNameFormatter
        return formatter.date(from: String(match.output.2) + String(match.output.3))
    }

    private static let utcNameFormatter = nameFormatter(utc: true)
    /// The older tool wrote its names in local time: the zone is left unset so it follows the
    /// default zone.
    private static let localNameFormatter = nameFormatter(utc: false)

    private static func nameFormatter(utc: Bool) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        if utc { formatter.timeZone = TimeZone(identifier: "UTC") }
        formatter.dateFormat = "yyyyMMddHHmmss"
        return formatter
    }

    /// The label when one was set, else the folder name: what the Backup column shows and sorts by.
    var displayName: String { label.isEmpty ? name : label }

    /// VoiceOver label for a backup row: display name, file count, size, date.
    var accessibilityLabel: String {
        let note = switch notCurrent {
        case .datedAhead: L(", dated in the future")
        case .unfinished: L(", not finished")
        case .recordUnread: L(", its record file could not be read")
        case nil: ""
        }
        let failed = note + (proFailed ? L(", Jamf Pro part failed")
            : proSkipped && !noJamfPro ? L(", Jamf Pro part skipped") : "")
        return L("\(displayName)\(failed), \(fileCount) files, \(sizeLabel), created \(createdLabel)")
    }

    /// VoiceOver summary describing the backup's content and purpose.
    var accessibilitySummary: String {
        return L("Configuration backup: \(displayName), \(fileCount) files, created \(createdLabel)")
    }
}

// MARK: - Custom EAs

struct CustomEA: Identifiable, Sendable {
    enum EAType: String, Sendable, CaseIterable, Identifiable {
        case boolean, percentage, version, text, date
        var id: String { rawValue }
    }
    var id: String { name }
    let name: String
    let column: String
    let type: EAType
    var warn: Int? = nil
    var crit: Int? = nil
    var currentVersions: [String]? = nil
    var warningDays: Int? = nil
    var trueValue: String? = nil
}

// MARK: - Devices

struct DeviceRow: Identifiable, Sendable {
    var id: String { serial }
    let name: String
    let serial: String
    var jamfID: String? = nil
    var numericJamfID: String? {
        guard let trimmed = jamfID?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty,
              trimmed.allSatisfy({ $0 >= "0" && $0 <= "9" }) else {
            return nil
        }
        return trimmed
    }
    let os: String
    let user: String
    let dept: String
    let lastSeen: String
    let fileVault: Bool
    let fails: Int
    let model: String
}

// MARK: - Dedicated device inventory

struct DevicePatchFailure: Identifiable, Sendable, Hashable {
    var id: String { "\(title)|\(status)|\(date)" }
    var title: String
    var status: String
    var date: String
    var latestVersion: String
}

struct PatchTitleSummary: Identifiable, Sendable, Hashable {
    var id: String { title }
    var title: String
    var latestVersion: String
    var compliant: Int
    var total: Int
    var complianceLabel: String
}

struct DeviceOSSummary: Identifiable, Sendable, Hashable {
    var id: String { version }
    var version: String
    var count: Int
    var pct: Double
    var colorHex: UInt32
}

struct DeviceInventoryRecord: Identifiable, Sendable, Hashable {
    var id: String
    var jamfID: String?
    var name: String
    var serial: String
    var osVersion: String
    var model: String
    /// `hardware.model` ("MacBook Air (M2, 2022)"); empty when the source carries none.
    var marketingModel = ""
    var user: String
    var email: String
    var department: String
    var building: String
    var site: String
    var ipAddress: String
    var assetTag: String
    var managedState: String
    /// The Mac's last check-in as the source wrote it (the name predates Jamf Pro's separate
    /// Last Contact, which `contactDate` holds).
    var lastContact: String
    var lastInventory: String
    var daysSinceContact: Int?
    /// The instant `daysSinceContact` was true: the snapshot day of a count read from
    /// `device-compliance` (`days_since_contact`), or the `now` a count was worked out from a date
    /// against. Nil means the time is unknown (a snapshot with no readable date), and a count with
    /// no time rules nothing out in `ContactGap.of`. `StaleRule` reads the count as it is.
    var checkInDaysAsOf: Date? = nil
    var stale: Bool
    var fileVault: String
    var sip: String
    var firewall: String
    var gatekeeper: String
    var bootstrapToken: String
    var patchFailures: [DevicePatchFailure]
    var source: String
    /// Whether the internal volume is hardware-encrypted (`HardwareEncryption`); nil unknown.
    var hardwareEncrypted: Bool? = nil
    /// Two rows of this Mac disagreed about `hardwareEncrypted` (`merge`), so it stays nil.
    var hardwareEncryptedConflicted = false
    /// Identifiers that, with `jamfID` and `serial`, say two rows are one Mac
    /// (`DeviceRecordMerger`). Nil when no source carried one. Nothing fills
    /// `platformID` yet: no Devices source reads the Platform API's device ID.
    var managementID: String? = nil
    var udid: String? = nil
    var platformID: String? = nil
    /// The three Jamf Pro dates as dates, for `StaleRule` and `ContactGap`: Last Check-in
    /// (`lastContact` is its text), Last Inventory Update (`lastInventory`) and Last Contact,
    /// which counts MDM and declarative device management too. Nil when no source carried it.
    var checkInDate: Date? = nil
    var inventoryDate: Date? = nil
    var contactDate: Date? = nil
    /// True when a source that dates every Mac (the `computers` snapshot) described this one,
    /// so a missing check-in or inventory date means it never had one.
    var carriesDates = false
    /// `NeverInventoried` held for the `computers` item: no inventory date and no OS version.
    var neverInventoried = false
    /// A source merged into this Mac called it unmanaged, whichever text `managedState` kept.
    /// Only the binary-missing judgement reads it (`isBinaryMissing`); the text stays the first
    /// row's, which the Managed column and the scope's keys read.
    var unmanagedInAnySource = false
    /// The management fields of the `computers` row (`ManagementHealth`); nil from any other source.
    var management: ManagementFacts? = nil
    /// Two rows of this Mac disagreed about `management` (`merge`), so it stays nil.
    var managementConflicted = false

    var displayName: String { name.isEmpty ? L("Unknown device") : name }
    var displaySerial: String { serial.isEmpty ? L("No serial") : serial }
    var patchFailureCount: Int { patchFailures.count }
    var numericJamfID: String? {
        guard let trimmed = jamfID?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty,
              trimmed.allSatisfy({ $0 >= "0" && $0 <= "9" }) else {
            return nil
        }
        return trimmed
    }

    /// Controls the policy counts as failing, plus a bootstrap token that is not escrowed,
    /// which the policy does not govern.
    func securityGapCount(policy: SecurityControlPolicy) -> Int {
        let controls = policy.gapCount(
            fileVault: fileVaultEnabled(policy: policy),
            sip: policy.reading(sip, for: .sip),
            firewall: policy.reading(firewall, for: .firewall),
            gatekeeper: policy.reading(gatekeeper, for: .gatekeeper),
            hardwareEncrypted: hardwareEncrypted) ?? 0
        let bootstrap = SecurityControlPolicy.reading(bootstrapToken)
        return controls + (bootstrap == false ? 1 : 0)
    }

    var searchableText: String {
        [
            jamfID ?? "", name, serial, osVersion, model, user, email, department, building, site,
            ipAddress, assetTag, managedState, source,
        ]
        .joined(separator: " ")
        .lowercased()
    }

    mutating func merge(_ other: DeviceInventoryRecord) {
        jamfID = firstNonEmpty(jamfID, other.jamfID)
        managementID = firstNonEmpty(managementID, other.managementID)
        udid = firstNonEmpty(udid, other.udid)
        platformID = firstNonEmpty(platformID, other.platformID)
        checkInDate = [checkInDate, other.checkInDate].compactMap { $0 }.max()
        inventoryDate = [inventoryDate, other.inventoryDate].compactMap { $0 }.max()
        contactDate = [contactDate, other.contactDate].compactMap { $0 }.max()
        carriesDates = carriesDates || other.carriesDates
        neverInventoried = neverInventoried || other.neverInventoried
        name = firstNonEmpty(name, other.name)
        serial = firstNonEmpty(serial, other.serial)
        osVersion = firstNonEmpty(osVersion, other.osVersion)
        model = firstNonEmpty(model, other.model)
        user = firstNonEmpty(user, other.user)
        email = firstNonEmpty(email, other.email)
        department = firstNonEmpty(department, other.department)
        building = firstNonEmpty(building, other.building)
        site = firstNonEmpty(site, other.site)
        ipAddress = firstNonEmpty(ipAddress, other.ipAddress)
        assetTag = firstNonEmpty(assetTag, other.assetTag)
        unmanagedInAnySource = unmanagedInAnySource || other.unmanagedInAnySource
            || BinaryMissing.anyUnmanaged(managedState, other.managedState)
        managedState = firstNonEmpty(managedState, other.managedState)
        lastContact = newestDateLabel(lastContact, other.lastContact)
        lastInventory = newestDateLabel(lastInventory, other.lastInventory)
        let kept = Self.keptCount((daysSinceContact, checkInDaysAsOf),
                                  (other.daysSinceContact, other.checkInDaysAsOf))
        (daysSinceContact, checkInDaysAsOf) = (kept.days, kept.asOf)
        stale = stale || other.stale
        fileVault = firstNonEmpty(fileVault, other.fileVault)
        sip = firstNonEmpty(sip, other.sip)
        firewall = firstNonEmpty(firewall, other.firewall)
        gatekeeper = firstNonEmpty(gatekeeper, other.gatekeeper)
        bootstrapToken = firstNonEmpty(bootstrapToken, other.bootstrapToken)
        // Sources that disagree are not a guess either way, in any row order. A row with no
        // answer takes the other's; `HardwareEncryption.index` treats that row as ambiguous.
        (hardwareEncrypted, hardwareEncryptedConflicted) = Self.settled(
            (hardwareEncrypted, hardwareEncryptedConflicted),
            (other.hardwareEncrypted, other.hardwareEncryptedConflicted))
        (management, managementConflicted) = Self.settled(
            (management, managementConflicted), (other.management, other.managementConflicted))
        for failure in other.patchFailures where !patchFailures.contains(failure) {
            patchFailures.append(failure)
        }
        source = [source, other.source]
            .filter { !$0.isEmpty }
            .reduce(into: [String]()) { acc, item in
                if !acc.contains(item) { acc.append(item) }
            }
            .joined(separator: " + ")
    }

    /// Of two counts of days since the check-in, the one that dates the later check-in (its day
    /// minus its count). Counts are whole days, so two check-ins less than a day apart are the
    /// same reading and keep the smaller count (the later day for equal counts), as the merge
    /// always has: `StaleRule` reads the count as it is, and it must not flip with the hour a
    /// snapshot was taken. A count with a known day beats one without, whose check-in cannot be
    /// dated; two without keep the smaller count.
    private static func keptCount(
        _ mine: (days: Int?, asOf: Date?), _ theirs: (days: Int?, asOf: Date?)
    ) -> (days: Int?, asOf: Date?) {
        guard let first = mine.days else { return theirs }
        guard let second = theirs.days else { return mine }
        switch (mine.asOf, theirs.asOf) {
        case let (mineAt?, theirsAt?):
            let mineDay = mineAt.addingTimeInterval(-Double(first) * 86_400)
            let theirsDay = theirsAt.addingTimeInterval(-Double(second) * 86_400)
            let apart = theirsDay.timeIntervalSince(mineDay)
            if abs(apart) >= 86_400 { return apart > 0 ? theirs : mine }
            if second != first { return second < first ? theirs : mine }
            return theirsAt > mineAt ? theirs : mine
        case (_?, nil): return mine
        case (nil, _?): return theirs
        case (nil, nil): return second < first ? theirs : mine
        }
    }

    /// One fact of two merged rows. A row without it takes the other's, equal values stand, and
    /// two that differ leave it unknown for good: `conflicted` keeps a later row from bringing
    /// back one of the answers, so the order of a Mac's rows does not decide the verdict.
    private static func settled<T: Equatable>(
        _ mine: (value: T?, conflicted: Bool), _ theirs: (value: T?, conflicted: Bool)
    ) -> (T?, Bool) {
        if mine.conflicted || theirs.conflicted { return (nil, true) }
        guard let first = mine.value, let second = theirs.value else {
            return (mine.value ?? theirs.value, false)
        }
        return first == second ? (first, false) : (nil, true)
    }

    static func empty(id: String, source: String) -> DeviceInventoryRecord {
        DeviceInventoryRecord(
            id: id,
            jamfID: nil,
            name: "",
            serial: "",
            osVersion: "",
            model: "",
            user: "",
            email: "",
            department: "",
            building: "",
            site: "",
            ipAddress: "",
            assetTag: "",
            managedState: "",
            lastContact: "",
            lastInventory: "",
            daysSinceContact: nil,
            stale: false,
            fileVault: "",
            sip: "",
            firewall: "",
            gatekeeper: "",
            bootstrapToken: "",
            patchFailures: [],
            source: source
        )
    }

    /// What the stale rule reads from this record.
    var staleInputs: StaleInputs {
        StaleInputs(
            checkInDays: daysSinceContact, checkIn: checkInDate, inventory: inventoryDate,
            contact: contactDate, carriesDates: carriesDates, flag: stale)
    }

    /// Whether the Mac is stale under `rule`: its oldest counted date is more than `rule.days`
    /// old, so a Mac at exactly the threshold is not. A record with none of those dates keeps
    /// the `stale` flag its sources set. A Mac whose Jamf binary is missing is never stale: it
    /// has its own state (`BinaryMissing`).
    func isStale(_ rule: StaleRule, judging: JudgingDate) -> Bool {
        rule.isStale(staleInputs, binaryMissing: isBinaryMissing, judging: judging)
    }

    /// `isStale` on the default basis, the last check-in alone.
    func isStale(atDays thresholdDays: Int, judging: JudgingDate) -> Bool {
        isStale(StaleRule(days: thresholdDays), judging: judging)
    }

    /// How old the oldest counted date is; nil when the record has none of them.
    func staleAge(_ rule: StaleRule, judging: JudgingDate) -> StaleAge? {
        rule.age(of: staleInputs, judging: judging)
    }

    /// The contact gap the Mac shows, if any (`ContactGap.of`). A Mac whose Jamf binary is
    /// missing shows none: its binary never checked in, which is a different finding.
    func contactGap(rule: StaleRule, gapDays: Int, now: Date) -> ContactGap? {
        guard !isBinaryMissing else { return nil }
        return ContactGap.of(
            checkIn: checkInDate, checkInDays: daysSinceContact, checkInDaysAsOf: checkInDaysAsOf,
            inventory: inventoryDate, contact: contactDate, staleDays: rule.days,
            gapDays: gapDays, now: now)
    }
}

struct DeviceInventorySnapshot: Sendable {
    var devices: [DeviceInventoryRecord]
    var patchTitles: [PatchTitleSummary]
    var sourceFiles: [String]
    var warnings: [String]
    /// The `warnings` about something passed over while its kind still read; the rest may be a
    /// read that failed (`ManagementCard.unreadableInventory`).
    var advisories: Set<String> = []
    var generatedDate: Date?
    /// The date of the `computers` snapshot the rows came from, which the safety net judges the
    /// inventory's day by; `generatedDate` is the date of whichever file supplied the Macs.
    var computersDate: Date?
    var isDemo: Bool
    /// The workspace's `security_policy`, which every gap and risk on the screen follows.
    var securityPolicy: SecurityControlPolicy = .default
    /// `thresholds.stale_device_days`, `stale_basis` and `contact_gap_days`, which the screens'
    /// stale counts and contact-gap lists follow.
    var staleDays = 30
    var staleBasis: [StaleBasis] = StaleBasis.default
    var contactGapDays = ContactGap.defaultDays
    /// Kinds whose newest file exists but could not be read or parsed (an oversize file, bad
    /// JSON, a link), each with the warning that says why; never shown as no devices.
    var unreadable: [String: String] = [:]
    /// The keys the summary leaves Macs out by (`UnmanagedKeys`), built from the same two files
    /// this load read, whatever the switch says; nil when neither file was read and for the demo.
    /// In memory for this load only. Every per-row Mac screen asks them which Macs are left out
    /// (`FleetScope.partition(_:keys:)`), so a count and the summary leave out the same Macs.
    var keys: UnmanagedKeys?
    /// The date of each file read, under `computers`, `device-compliance` and
    /// `patch-device-failures`. A kind not read or undated is absent.
    var fileDates: [String: Date] = [:]
    /// The day the Macs' ages are counted to: the newer of the two Mac files that supplied them.
    /// Nil for a snapshot built from no files, which its readers judge at now.
    var judging: JudgingDate?

    static let empty = DeviceInventorySnapshot(
        devices: [], patchTitles: [], sourceFiles: [], warnings: [],
        generatedDate: nil, isDemo: false
    )

    /// Why the newest computers snapshot could not be read (a `null` file, one cut off, over the
    /// limit or a link); nil when it read or there is none. Every screen that takes the Mac list
    /// asks here, so a damaged file is never no Macs or no inventory yet.
    var computersUnreadable: String? { unreadable["computers"] }

    var totalDevices: Int { devices.count }
    var securityGapCount: Int {
        devices.filter { $0.securityGapCount(policy: securityPolicy) > 0 }.count
    }

    /// Macs enrolled but without the Jamf binary (`BinaryMissing`), counted apart from stale.
    var binaryMissingCount: Int { devices.filter(\.isBinaryMissing).count }

    /// The Macs MDM reaches whose check-in or inventory has fallen behind, by kind.
    func contactGaps(
        staleDays: Int, now: Date
    ) -> [ContactGap: [DeviceInventoryRecord]] {
        let rule = StaleRule(days: staleDays, basis: staleBasis)
        var found: [ContactGap: [DeviceInventoryRecord]] = [:]
        for device in devices {
            if let gap = device.contactGap(rule: rule, gapDays: contactGapDays, now: now) {
                found[gap, default: []].append(device)
            }
        }
        return found
    }

    var osDistribution: [DeviceOSSummary] {
        let counts = Dictionary(grouping: devices.filter { !$0.osVersion.isEmpty }, by: \.osVersion)
            .mapValues(\.count)
        let total = max(counts.values.reduce(0, +), 1)
        let ranked = counts.sorted { lhs, rhs in
            if lhs.value == rhs.value { return lhs.key > rhs.key }
            return lhs.value > rhs.value
        }
        let colors = ChartPalette.hexes(for: .version, keys: ranked.map(\.key), scheme: .dark)
        return zip(ranked, colors).map { item, hex in
            DeviceOSSummary(
                version: item.key,
                count: item.value,
                pct: Double(item.value) / Double(total) * 100,
                colorHex: hex
            )
        }
    }
}

struct DeviceDetail: Identifiable, Sendable {
    var id: String { lookupID }
    let lookupID: String
    let title: String
    let sections: [DeviceDetailSection]
    let warnings: [String]

    static func decode(from data: Data, lookupID: String) throws -> DeviceDetail {
        let object = try JSONSerialization.jsonObject(with: data)
        let sections = buildSections(from: object)
        return DeviceDetail(
            lookupID: lookupID,
            title: lookupID.isEmpty ? L("Device Detail") : lookupID,
            sections: sections,
            warnings: sections.isEmpty ? [L("jamf-cli returned no displayable detail rows.")] : []
        )
    }
}

struct DeviceDetailSection: Identifiable, Sendable {
    var id: String { title }
    let title: String
    let items: [DeviceDetailItem]
}

struct DeviceDetailItem: Identifiable, Sendable {
    let id: UUID
    let label: String
    let value: String
    let note: String

    init(label: String, value: String, note: String = "") {
        self.id = UUID()
        self.label = label
        self.value = value
        self.note = note
    }
}

private extension DeviceDetail {
    static func buildSections(from object: Any) -> [DeviceDetailSection] {
        var grouped: [String: [DeviceDetailItem]] = [:]
        var order: [String] = []

        func append(_ section: String, _ item: DeviceDetailItem) {
            let title = cleaned(section).isEmpty ? L("Details") : cleaned(section)
            if grouped[title] == nil { order.append(title) }
            grouped[title, default: []].append(item)
        }

        if let rows = object as? [[String: Any]] {
            appendRows(rows, defaultSection: L("Details"), append: append)
        } else if let dict = object as? [String: Any] {
            appendDictionary(dict, append: append)
        }

        return order.compactMap { title in
            guard let items = grouped[title], !items.isEmpty else { return nil }
            return DeviceDetailSection(title: title, items: items)
        }
    }

    static func appendDictionary(
        _ dict: [String: Any],
        append: (String, DeviceDetailItem) -> Void
    ) {
        for key in dict.keys.sorted() {
            guard !metadataKeys.contains(key) else { continue }
            let value = dict[key]
            if let rows = value as? [[String: Any]] {
                appendRows(rows, defaultSection: titleLabel(key), append: append)
            } else if let nested = value as? [String: Any] {
                appendNested(nested, section: titleLabel(key), prefix: "", append: append)
            } else {
                let display = displayValue(value)
                if !display.isEmpty {
                    append(L("Details"), DeviceDetailItem(label: titleLabel(key), value: display))
                }
            }
        }
    }

    static func appendNested(
        _ dict: [String: Any],
        section: String,
        prefix: String,
        append: (String, DeviceDetailItem) -> Void
    ) {
        for key in dict.keys.sorted() {
            guard !metadataKeys.contains(key) else { continue }
            let label = prefix.isEmpty ? titleLabel(key) : "\(prefix) / \(titleLabel(key))"
            let value = dict[key]
            if let nested = value as? [String: Any] {
                appendNested(nested, section: section, prefix: label, append: append)
            } else {
                let display = displayValue(value)
                if !display.isEmpty {
                    append(section, DeviceDetailItem(label: label, value: display))
                }
            }
        }
    }

    static func appendRows(
        _ rows: [[String: Any]],
        defaultSection: String,
        append: (String, DeviceDetailItem) -> Void
    ) {
        for row in rows {
            let section = firstString(row, ["section", "category", "group", "type"]) ?? defaultSection
            let label = firstString(row, ["resource", "name", "label", "field", "key", "title"])
                ?? fallbackLabel(row)
            // A row that carries a `value` key, even an empty one, has said what its
            // value is; hunting for a fallback echoed the `resource` label back as
            // the value ("Department: Department", 2.8.0 field pass).
            let value = firstString(row, ["value", "status", "result", "state", "last_action", "date"])
                ?? (row["value"] == nil ? fallbackValue(row) : nil)
            let note = firstString(row, ["detail", "details", "message", "updated", "timestamp"]) ?? ""
            let labelText = label ?? ""
            let valueText = value ?? ""

            if !labelText.isEmpty || !valueText.isEmpty {
                append(
                    section,
                    DeviceDetailItem(
                        label: labelText.isEmpty ? L("Value") : labelText,
                        value: valueText.isEmpty ? "N/A" : valueText,
                        note: note
                    )
                )
            } else if let data = row["data"] as? [String: Any] {
                appendNested(data, section: section, prefix: "", append: append)
            }
        }
    }

    static func fallbackLabel(_ row: [String: Any]) -> String? {
        for key in row.keys.sorted() where !metadataKeys.contains(key) {
            if displayValue(row[key]).isEmpty { continue }
            return titleLabel(key)
        }
        return nil
    }

    static func fallbackValue(_ row: [String: Any]) -> String? {
        for key in row.keys.sorted() where !metadataKeys.contains(key) {
            let value = displayValue(row[key])
            if !value.isEmpty { return value }
        }
        return nil
    }

    static func firstString(_ row: [String: Any], _ keys: [String]) -> String? {
        for key in keys {
            let value = displayValue(row[key])
            if !value.isEmpty { return value }
        }
        return nil
    }

    static func displayValue(_ value: Any?) -> String {
        switch value {
        case let value as String:
            return cleaned(value)
        case let value as Bool:
            return value ? "true" : "false"
        case let value as NSNumber:
            return value.stringValue
        case let value as [Any]:
            return value.isEmpty ? "" : value.count == 1
                ? L("\(value.count) item") : L("\(value.count) items")
        case let value as [String: Any]:
            return value.isEmpty ? "" : value.count == 1
                ? L("\(value.count) field") : L("\(value.count) fields")
        default:
            return ""
        }
    }

    static func titleLabel(_ value: String) -> String {
        cleaned(value)
            .replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: "-", with: " ")
            .split(separator: " ")
            .map { word in word.prefix(1).uppercased() + word.dropFirst() }
            .joined(separator: " ")
    }

    /// Control and format characters removed (the device-detail cache is peer-writable and
    /// names are endpoint-set), lines joined with a space, cut with a "(truncated)" note.
    static func cleaned(_ value: String) -> String {
        let flat = value.components(separatedBy: .newlines).joined(separator: " ")
        let shown = ConfigSchema.fullDisplayText(flat)
        let text = shown.text.trimmingCharacters(in: .whitespacesAndNewlines)
        return shown.truncated ? text + " (truncated)" : text
    }

    static var metadataKeys: Set<String> {
        ["section", "category", "group", "type", "data"]
    }
}

private func firstNonEmpty(_ lhs: String, _ rhs: String) -> String {
    lhs.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? rhs : lhs
}

private func firstNonEmpty(_ lhs: String?, _ rhs: String?) -> String? {
    let trimmed = lhs?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    return trimmed.isEmpty ? rhs : lhs
}

/// The label whose date is later; a readable date beats text that is not one.
private func newestDateLabel(_ lhs: String, _ rhs: String) -> String {
    let parse = { (label: String) in
        DeviceInventoryService.parseDate(label.trimmingCharacters(in: .whitespacesAndNewlines))
    }
    switch (parse(lhs), parse(rhs)) {
    case let (mine?, theirs?): return theirs > mine ? rhs : lhs
    case (nil, .some): return rhs
    case (.some, nil): return lhs
    case (nil, nil): return firstNonEmpty(lhs, rhs)
    }
}

extension DeviceInventoryRecord {
    /// FileVault as on or off under the workspace's vocabulary
    /// (`SecurityControlPolicy.reading(_:for:)`); nil when the inventory carried no value or
    /// neither answer, such as ENCRYPTING or UNKNOWN, so the Overview's Recent Activity shows
    /// "—" instead of a guess.
    func fileVaultEnabled(policy: SecurityControlPolicy) -> Bool? {
        policy.reading(fileVault, for: .fileVault)
    }
}

// MARK: - Token status

/// Read-only snapshot of a jamf-cli auth token for one profile.
/// Populated by `CLIBridge.tokenStatus(for:)` using `jamf-cli pro auth token --output json`.
///
/// JSON shape (jamf-cli v1.9+):
///   { "token": "eyJ...", "expires_at": "2026-05-04T13:38:38Z" }
/// `expires_at` is omitted when the profile uses a static token file (bearer-token auth).
///
/// - Note: The token itself is never kept. Instances decoded from persisted storage re-derive
///   `isValid` from the stored `Bool`. Re-probe via `CLIBridge.tokenStatus(for:)`
///   before making any auth decisions — decoded instances are for display only.
struct TokenStatus: Sendable, Codable {
    let profile: String
    /// Parsed from `expires_at`; nil when jamf-cli omits it (token-file auth).
    let expiresAt: Date?
    /// True when jamf-cli returned a token without error (exit 0).
    let isValid: Bool
    /// True when jamf-cli could not read the profile's credentials because the login keychain
    /// is locked; `isValid` is false then, but re-authenticating is not the fix.
    let keychainLocked: Bool
    /// True when the server did not answer, so nothing is known about the credentials.
    let serverUnreachable: Bool

    /// True when the token has a known expiry and that expiry is in the past.
    var isExpired: Bool {
        guard let expiresAt else { return false }
        return expiresAt < Date()
    }

    enum CodingKeys: String, CodingKey {
        case profile, expiresAt, isValid, keychainLocked, serverUnreachable
    }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        profile = try c.decode(String.self, forKey: .profile)
        expiresAt = try c.decodeIfPresent(Date.self, forKey: .expiresAt)
        isValid = try c.decode(Bool.self, forKey: .isValid)
        keychainLocked = try c.decodeIfPresent(Bool.self, forKey: .keychainLocked) ?? false
        serverUnreachable =
            try c.decodeIfPresent(Bool.self, forKey: .serverUnreachable) ?? false
    }

    private init(
        profile: String, expiresAt: Date?, isValid: Bool, keychainLocked: Bool = false,
        serverUnreachable: Bool = false
    ) {
        self.profile = profile
        self.expiresAt = expiresAt
        self.isValid = isValid
        self.keychainLocked = keychainLocked
        self.serverUnreachable = serverUnreachable
    }

    /// The server did not answer the probe.
    static func unreachable(profile: String) -> TokenStatus {
        TokenStatus(profile: profile, expiresAt: nil, isValid: false, serverUnreachable: true)
    }

    /// The probe could not read `profile`'s credentials from a locked login keychain.
    static func keychainLocked(profile: String) -> TokenStatus {
        TokenStatus(profile: profile, expiresAt: nil, isValid: false, keychainLocked: true)
    }

    /// Factory for constructing a `TokenStatus`. Prefer this over direct memberwise init.
    static func make(profile: String, token: String?, expiresAt: Date?) -> TokenStatus {
        guard !profile.isEmpty else {
            return TokenStatus(profile: "", expiresAt: nil, isValid: false)
        }
        return TokenStatus(
            profile: profile,
            expiresAt: expiresAt,
            isValid: !(token ?? "").isEmpty
        )
    }
}

// MARK: - Trend metric

struct TrendSeries: Identifiable, Sendable {
    /// The seven figures a mobile platform has a line for, one to one with
    /// `Metric.mobileMetrics`, so a platform FileVault line cannot be written.
    enum MobileFigure: String, CaseIterable, Hashable, Sendable {
        case managed, osCurrent, passcode, supervised, dataProtection, stale, jailbroken

        /// The figure `metric` is the all-mobile pool of; nil for any other metric, a platform
        /// line included.
        init?(metric: Metric) {
            guard let figure = Self.allCases.first(where: { $0.metric == metric }) else {
                return nil
            }
            self = figure
        }

        /// The all-mobile figure this one is the per-platform cut of.
        var metric: Metric {
            switch self {
            case .managed: .mobileManaged
            case .osCurrent: .mobileOSCurrent
            case .passcode: .mobilePasscode
            case .supervised: .mobileSupervised
            case .dataProtection: .mobileDataProtection
            case .stale: .mobileStale
            case .jailbroken: .mobileJailbroken
            }
        }
    }

    enum Metric: CaseIterable, Identifiable, Hashable, Sendable, RawRepresentable {
        // .edrAgent keeps the legacy "crowdstrike" raw value so persisted
        // score-card selections and the summary.json field name stay valid.
        // The user-visible name is config-driven (`security_policy.edr_agent`, else the
        // first security_agents entry); the generic fallback is "EDR agent coverage".
        case stability, activeDevices, compliance, fileVault, osCurrent
        case edrAgent
        case stale, patch
        /// Weighted security score (0–100), read from summary.json.
        case securityScore
        /// Per-baseline mSCP compliance band trend. Shows stacked-area chart
        /// of device counts by compliance band (Pass/Low/Medium/High) over time.
        /// Only appears in TrendsView metric picker when mscpBands history exists.
        case mscpBandTrend
        /// Historical Mac count (`totalDevices`, every computer record; labelled "Computers"). Jamf Pro itself
        /// can't answer "how many managed Macs did we have on <past date>", but every archived
        /// summary can. Mobile devices are `.mobileManaged`. Raw value kept for stored selections.
        case managedDevices
        /// Share of Macs with each control on, read from the summary's own shares.
        /// Appended last so `allCases` keeps every older position.
        case sip, firewall, gatekeeper
        /// Coverage of one configured security agent, read from the summary's
        /// `securityAgentCoverage`. The agent the score counts as EDR is `.edrAgent`, so a
        /// workspace offers `.agent` only for the others. Its raw value is `agent:<name>`.
        case agent(String)
        /// The summary's `mobile` figures (mobile spec 4.1), counted apart from Macs.
        case mobileManaged, mobileOSCurrent, mobilePasscode, mobileSupervised,
             mobileDataProtection, mobileStale, mobileJailbroken
        /// The summary's Jamf Protect figures (P9), offered only where the environment has Protect.
        case protectComputers, protectMatched, protectOpenAlerts
        /// Protect agent currency (wave E): Macs behind, counted, lower is better.
        case protectSignaturesBehind, protectAgentBehind, protectDisconnected
        /// The summary's Jamf Security Cloud figures (P12), offered only where the environment
        /// has Security Cloud.
        case securityCloudDevices, securityCloudMatched, securityCloudHighRisk
        case securityCloudMediumRisk
        /// The Jamf Pro server's own health (wave A), offered only on a Jamf Pro workspace whose
        /// summaries carry it: days to the soonest credential expiry (computed from the stored
        /// expiries, and negative once one has passed) and the notifications the login sees.
        case serverCredentialSoonestDays, jamfProNotifications
        /// LAPS rotations pending (opt-in admin hygiene).
        case lapsPending
        case adeSyncFailing
        /// App Installers deployments and patch policies at warning or critical (wave C),
        /// offered on a Jamf Pro workspace whose summaries carry them; never score cards.
        case appInstallersAtLevel, patchPoliciesAtLevel
        /// Management Health's four shares of managed Macs (`DailySummary.management`), offered
        /// on a Jamf Pro workspace whose summaries carry them; never score cards.
        case mdmProfileNotExpired, userApprovedMdm, automatedEnrollment, attested
        /// One mobile platform's cut of a mobile figure (`platform` is a `mobile.platforms` key),
        /// read from that platform's entry on each day. Never in a stored list: its raw value is
        /// written for an id and a log, and `init?(rawValue:)` refuses it.
        case mobilePlatform(String, MobileFigure)

        /// Every metric that does not depend on the workspace, in their original order. The
        /// agent metrics come from `security_agents`, so they are not listed here.
        static let allCases: [Metric] = [
            .stability, .activeDevices, .compliance, .fileVault, .osCurrent, .edrAgent, .stale,
            .patch, .securityScore, .mscpBandTrend, .managedDevices, .sip, .firewall,
            .gatekeeper,
        ]

        /// The mobile metrics, offered only where a summary carries them, so they are not in
        /// `allCases` (whose list the Overview's score cards also offer).
        static let mobileMetrics: [Metric] = [
            .mobileManaged, .mobileOSCurrent, .mobilePasscode, .mobileSupervised,
            .mobileDataProtection, .mobileStale, .mobileJailbroken,
        ]

        /// What a Jamf School summary can measure: device counts, the Mac stale count and OS
        /// currency, and the mobile figures School rows carry (the Trends screen offers each only
        /// once a summary has it). Every other metric reads a figure School does not carry.
        static let schoolMetrics: [Metric] = [
            .managedDevices, .stale, .osCurrent,
            .mobileManaged, .mobileSupervised, .mobileStale, .mobileOSCurrent,
        ]

        /// The Protect metrics, offered only where a summary carries them and Protect is in the
        /// environment, so they are not in `allCases`.
        static let protectMetrics: [Metric] = [
            .protectComputers, .protectMatched, .protectOpenAlerts, .protectSignaturesBehind,
            .protectAgentBehind, .protectDisconnected,
        ]

        static let securityCloudMetrics: [Metric] = [
            .securityCloudDevices, .securityCloudMatched, .securityCloudHighRisk,
            .securityCloudMediumRisk,
        ]

        static let serverHealthMetrics: [Metric] = [
            .serverCredentialSoonestDays, .jamfProNotifications, .lapsPending, .adeSyncFailing,
        ]

        var isServerHealth: Bool { Self.serverHealthMetrics.contains(self) }

        static let deploymentMetrics: [Metric] = [.appInstallersAtLevel, .patchPoliciesAtLevel]

        var isDeployment: Bool { Self.deploymentMetrics.contains(self) }

        static let managementMetrics: [Metric] = [
            .mdmProfileNotExpired, .userApprovedMdm, .automatedEnrollment, .attested,
        ]

        var isManagement: Bool { Self.managementMetrics.contains(self) }
        var isMobile: Bool { Self.mobileMetrics.contains(self) }
        /// `isMobile` stays the all-mobile list, false for a platform line, so each `isMobile`
        /// reader names this beside it.
        var isPlatformLine: Bool {
            if case .mobilePlatform = self { true } else { false }
        }
        var isProtect: Bool { Self.protectMetrics.contains(self) }
        var isSecurityCloud: Bool { Self.securityCloudMetrics.contains(self) }

        /// The Trends heading a figure sits under. `platform` is one mobile platform's own lines.
        enum Group: Hashable, Sendable {
            case macs, allMobile, platform(String), protect, securityCloud, server, deployment

            /// The heading's words. A platform word is a fixed English name shown as it is.
            var title: String {
                switch self {
                case .macs: L("Macs")
                case .allMobile: L("All mobile devices")
                case .platform(let word):
                    word == TrendPlatforms.otherKey ? L("Other mobile devices") : LShown(word)
                case .protect: L("Jamf Protect")
                case .securityCloud: L("Jamf Security Cloud")
                case .server: L("Server")
                case .deployment: L("Deployment")
                }
            }
        }

        /// No default, so a new figure needs a heading here (as `polarity` needs a direction).
        var group: Group {
            switch self {
            case .stability, .activeDevices, .compliance, .fileVault, .osCurrent, .edrAgent,
                 .stale, .patch, .securityScore, .mscpBandTrend, .managedDevices, .sip,
                 .firewall, .gatekeeper, .agent, .mdmProfileNotExpired, .userApprovedMdm,
                 .automatedEnrollment, .attested: .macs
            case .mobileManaged, .mobileOSCurrent, .mobilePasscode, .mobileSupervised,
                 .mobileDataProtection, .mobileStale, .mobileJailbroken: .allMobile
            case .protectComputers, .protectMatched, .protectOpenAlerts,
                 .protectSignaturesBehind, .protectAgentBehind, .protectDisconnected: .protect
            case .securityCloudDevices, .securityCloudMatched, .securityCloudHighRisk,
                 .securityCloudMediumRisk:
                .securityCloud
            case .serverCredentialSoonestDays, .jamfProNotifications, .lapsPending,
                 .adeSyncFailing: .server
            case .appInstallersAtLevel, .patchPoliciesAtLevel: .deployment
            case .mobilePlatform(let word, _): .platform(word)
            }
        }

        /// What a figure counts (the Covers column of the figure table): the Overview's platform
        /// lens keeps, swaps or leaves out a card by it.
        enum Coverage: Sendable {
            /// Macs, Macs from the server (a server-side count of Mac work), one mobile
            /// platform, every mobile device, Jamf Protect computers, Security Cloud devices
            /// on any platform, and the Jamf Pro server itself.
            case macs, macsFromServer, platform, allMobile, protectComputers, securityCloud, server
        }

        /// No default, so a new figure needs a Covers value here (as `group` needs a heading).
        var covers: Coverage {
            switch self {
            case .stability, .activeDevices, .compliance, .fileVault, .osCurrent, .edrAgent,
                 .stale, .patch, .securityScore, .mscpBandTrend, .managedDevices, .sip,
                 .firewall, .gatekeeper, .agent, .mdmProfileNotExpired, .userApprovedMdm,
                 .automatedEnrollment, .attested: .macs
            case .mobileManaged, .mobileOSCurrent, .mobilePasscode, .mobileSupervised,
                 .mobileDataProtection, .mobileStale, .mobileJailbroken: .allMobile
            case .protectComputers, .protectMatched, .protectOpenAlerts,
                 .protectSignaturesBehind, .protectAgentBehind, .protectDisconnected:
                .protectComputers
            case .securityCloudDevices, .securityCloudMatched, .securityCloudHighRisk,
                 .securityCloudMediumRisk:
                .securityCloud
            case .serverCredentialSoonestDays, .jamfProNotifications, .adeSyncFailing: .server
            case .lapsPending, .appInstallersAtLevel, .patchPoliciesAtLevel: .macsFromServer
            case .mobilePlatform: .platform
            }
        }

        static let agentPrefix = "agent:"
        static let platformPrefix = "platform:"

        var id: String { rawValue }

        var rawValue: String {
            switch self {
            case .stability: return "stability"
            case .activeDevices: return "activeDevices"
            case .compliance: return "compliance"
            case .fileVault: return "fileVault"
            case .osCurrent: return "osCurrent"
            case .edrAgent: return "crowdstrike"
            case .stale: return "stale"
            case .patch: return "patch"
            case .securityScore: return "securityScore"
            case .mscpBandTrend: return "mscpBandTrend"
            case .managedDevices: return "managedDevices"
            case .sip: return "sip"
            case .firewall: return "firewall"
            case .gatekeeper: return "gatekeeper"
            case .agent(let name): return Self.agentPrefix + Self.encoded(name)
            case .mobileManaged: return "mobileManaged"
            case .mobileOSCurrent: return "mobileOSCurrent"
            case .mobilePasscode: return "mobilePasscode"
            case .mobileSupervised: return "mobileSupervised"
            case .mobileDataProtection: return "mobileDataProtection"
            case .mobileStale: return "mobileStale"
            case .mobileJailbroken: return "mobileJailbroken"
            case .protectComputers: return "protectComputers"
            case .protectMatched: return "protectMatched"
            case .protectOpenAlerts: return "protectOpenAlerts"
            case .protectSignaturesBehind: return "protectSignaturesBehind"
            case .protectAgentBehind: return "protectAgentBehind"
            case .protectDisconnected: return "protectDisconnected"
            case .securityCloudDevices: return "securityCloudDevices"
            case .securityCloudMatched: return "securityCloudMatched"
            case .securityCloudHighRisk: return "securityCloudHighRisk"
            case .securityCloudMediumRisk: return "securityCloudMediumRisk"
            case .serverCredentialSoonestDays: return "serverCredentialSoonestDays"
            case .jamfProNotifications: return "jamfProNotifications"
            case .lapsPending: return "lapsPending"
            case .adeSyncFailing: return "adeSyncFailing"
            case .appInstallersAtLevel: return "appInstallersAtLevel"
            case .patchPoliciesAtLevel: return "patchPoliciesAtLevel"
            case .mdmProfileNotExpired: return "mdmProfileNotExpired"
            case .userApprovedMdm: return "userApprovedMdm"
            case .automatedEnrollment: return "automatedEnrollment"
            case .attested: return "attested"
            case .mobilePlatform(let word, let figure):
                return Self.platformPrefix + Self.encoded(word)
                    .replacingOccurrences(of: ":", with: "%3A") + ":" + figure.rawValue
            }
        }

        /// A saved value: a fixed metric by its raw value, or `agent:<name>`. Anything else is
        /// nil, so a selection from a newer or older build drops the key and keeps the rest.
        init?(rawValue: String) {
            if rawValue.hasPrefix(Self.agentPrefix) {
                let name = Self.decoded(String(rawValue.dropFirst(Self.agentPrefix.count)))
                guard !name.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
                self = .agent(name)
                return
            }
            guard let match = (Self.allCases + Self.mobileMetrics + Self.protectMetrics
                + Self.securityCloudMetrics + Self.serverHealthMetrics + Self.deploymentMetrics
                + Self.managementMetrics)
                .first(where: { $0.rawValue == rawValue }) else {
                return nil
            }
            self = match
        }

        /// A saved list is comma-separated, so a name's `%` and `,` are escaped.
        private static func encoded(_ name: String) -> String {
            name.replacingOccurrences(of: "%", with: "%25")
                .replacingOccurrences(of: ",", with: "%2C")
        }

        private static func decoded(_ text: String) -> String {
            text.replacingOccurrences(of: "%2C", with: ",")
                .replacingOccurrences(of: "%25", with: "%")
        }

        var displayLabel: String {
            switch self {
            case .stability:     return L("Stability Index")
            case .activeDevices: return L("Active Computers")
            case .compliance:    return L("Compliance Benchmark")
            case .fileVault:     return L("FileVault Encryption")
            case .osCurrent:     return L("On Current macOS")
            case .edrAgent:      return L("EDR agent coverage")
            case .stale:         return L("Stale Computers (>30d)")
            case .patch:         return L("Patch Compliance")
            case .securityScore: return L("Security Score (Weighted)")
            case .mscpBandTrend: return L("mSCP Compliance Bands")
            case .managedDevices: return L("Computers")
            case .sip:           return L("System Integrity Protection")
            case .firewall:      return L("Firewall Enabled")
            case .gatekeeper:    return L("Gatekeeper Enabled")
            case .agent(let name): return L("\(ConfigSchema.displayText(name)) coverage")
            case .mobileManaged: return L("Managed mobile devices")
            case .mobileOSCurrent: return L("Mobile devices on current OS")
            case .mobilePasscode: return L("Mobile passcode compliant")
            case .mobileSupervised: return L("Supervised mobile devices")
            case .mobileDataProtection: return L("Mobile data protection")
            case .mobileStale: return L("Stale mobile devices")
            case .mobileJailbroken: return L("Jailbroken mobile devices")
            case .protectComputers: return L("Jamf Protect computers")
            case .protectMatched: return L("Jamf Protect match with inventory")
            case .protectOpenAlerts: return L("Jamf Protect open alerts")
            case .protectSignaturesBehind: return L("Jamf Protect signatures behind")
            case .protectAgentBehind: return L("Jamf Protect agents behind the installer")
            case .protectDisconnected: return L("Jamf Protect disconnected over a day")
            case .securityCloudDevices: return L("Security Cloud devices")
            case .securityCloudMatched: return L("Security Cloud match with inventory")
            case .securityCloudHighRisk: return L("Security Cloud high-risk devices")
            case .securityCloudMediumRisk: return L("Security Cloud medium-risk devices")
            case .serverCredentialSoonestDays: return L("Days to the soonest server credential expiry")
            case .jamfProNotifications: return L("Jamf Pro notifications")
            case .lapsPending: return L("LAPS rotations pending")
            case .adeSyncFailing: return L("ADE syncs failing")
            case .appInstallersAtLevel: return L("App Installers deployments at a level")
            case .patchPoliciesAtLevel: return L("Patch policies at a level")
            case .mdmProfileNotExpired: return L("MDM profile not expired")
            case .userApprovedMdm: return L("User-approved MDM")
            case .automatedEnrollment: return L("Automated Device Enrollment")
            case .attested: return L("Attested")
            case .mobilePlatform(let word, let figure):
                return L("\(LShown(word)): \(figure.metric.displayLabel)")
            }
        }

        /// The agent a `.agent` metric follows.
        var agentName: String? {
            if case .agent(let name) = self { return name }
            return nil
        }

        /// The label from a view's `MetricLabelInputs`.
        func displayLabel(_ inputs: MetricLabelInputs) -> String {
            displayLabel(benchmarkLabel: inputs.benchmarkLabel, edrAgentName: inputs.edrAgentName,
                         complianceIsProxy: inputs.complianceIsProxy, staleDays: inputs.staleDays,
                         agentNames: inputs.agentNames)
        }

        /// Returns the tenant-specific label when one is configured; otherwise
        /// the metric's static `displayLabel`. `.stale` names `staleDays`. `.compliance` follows
        /// `compliance.baseline_label`, unless the figure is the four-control proxy
        /// (`complianceIsProxy`), which is never named after a benchmark; `.edrAgent` follows
        /// the agent the score counts as EDR (e.g. "CrowdStrike Falcon coverage").
        func displayLabel(
            benchmarkLabel: String?, edrAgentName: String? = nil, complianceIsProxy: Bool = false,
            staleDays: Int? = nil, agentNames: [String] = []
        ) -> String {
            // The workspace's own `stale_device_days`, never a fixed 30.
            if case .stale = self, let days = staleDays { return L("Stale Computers (>\(days)d)") }
            if case .compliance = self, complianceIsProxy {
                return L("Compliance (4-control proxy)")
            }
            // Both names come from config.yaml: capped and stripped like every file text.
            if case .compliance = self, let b = benchmarkLabel, !b.isEmpty {
                return ConfigSchema.displayText(b)
            }
            // An EDR agent the list lacks is numbered after it.
            let agents = MetricLabelInputs.agentLabels(
                agentNames: agentNames + [edrAgentName].compactMap { $0 })
            if case .edrAgent = self, let e = edrAgentName, !e.isEmpty {
                return L("\(agents[e] ?? ConfigSchema.displayText(e)) coverage")
            }
            if case .agent(let name) = self {
                return L("\(agents[name] ?? ConfigSchema.displayText(name)) coverage")
            }
            return displayLabel
        }
        var unit: String {
            if case .mobilePlatform(_, let figure) = self { return figure.metric.unit }
            switch self {
            case .stale, .activeDevices, .mscpBandTrend, .managedDevices, .mobileManaged,
                 .mobileStale, .mobileJailbroken, .protectComputers,
                 .protectOpenAlerts, .securityCloudDevices,
                 .securityCloudHighRisk, .securityCloudMediumRisk, .jamfProNotifications,
                 .lapsPending, .adeSyncFailing,
                 .appInstallersAtLevel, .patchPoliciesAtLevel,
                 .protectSignaturesBehind, .protectAgentBehind, .protectDisconnected: return ""
            case .serverCredentialSoonestDays: return " days"
            default: return "%"
            }
        }

        /// Fewer stale devices is better; a device count has no good direction; every other
        /// metric is a share or score where higher is better. No default, so a new metric
        /// needs a decision here. Read by the Trends colours and the AI trend input alike.
        var polarity: FleetInsightInput.Polarity {
            switch self {
            case .stale, .mobileStale, .mobileJailbroken, .protectOpenAlerts,
                 .securityCloudHighRisk, .securityCloudMediumRisk, .jamfProNotifications,
                 .lapsPending, .adeSyncFailing, .appInstallersAtLevel, .patchPoliciesAtLevel,
                 .protectSignaturesBehind, .protectAgentBehind, .protectDisconnected: .lowerIsBetter
            // Both are shares, but an organization may enroll by hand on purpose and hardware or
            // setup decides attestation (`ManagementHealth.Finding.kind`), so neither is a gap.
            case .activeDevices, .mscpBandTrend, .managedDevices, .mobileManaged,
                 .protectComputers, .securityCloudDevices, .automatedEnrollment, .attested:
                .neutral
            case .stability, .compliance, .fileVault, .osCurrent, .edrAgent, .agent, .patch,
                 .securityScore, .sip, .firewall, .gatekeeper, .mobileOSCurrent, .mobilePasscode,
                 .mobileSupervised, .mobileDataProtection, .protectMatched,
                 .securityCloudMatched, .serverCredentialSoonestDays, .mdmProfileNotExpired,
                 .userApprovedMdm: .higherIsBetter
            case .mobilePlatform(_, let figure): figure.metric.polarity
            }
        }
        /// A count of devices, not a share or score: the Trends axis fits its top to the data
        /// instead of a fixed frame, so a small fleet is not drawn flat at the bottom.
        var isDeviceCount: Bool {
            if case .mobilePlatform(_, let figure) = self { return figure.metric.isDeviceCount }
            return switch self {
            case .managedDevices, .activeDevices, .stale, .mobileManaged, .mobileStale,
                 .mobileJailbroken, .protectComputers, .protectOpenAlerts,
                 .securityCloudDevices, .securityCloudHighRisk, .securityCloudMediumRisk,
                 .jamfProNotifications, .lapsPending, .adeSyncFailing, .appInstallersAtLevel,
                 .patchPoliciesAtLevel, .protectSignaturesBehind, .protectAgentBehind,
                 .protectDisconnected: true
            default: false
            }
        }
        var minY: Double {
            switch self {
            case .activeDevices, .mscpBandTrend, .managedDevices, .mobileManaged, .mobileStale,
                 .mobileJailbroken, .protectComputers, .protectOpenAlerts,
                 .securityCloudDevices, .securityCloudHighRisk, .securityCloudMediumRisk,
                 .jamfProNotifications, .lapsPending, .adeSyncFailing, .serverCredentialSoonestDays,
                 .appInstallersAtLevel, .patchPoliciesAtLevel, .mdmProfileNotExpired,
                 .userApprovedMdm, .automatedEnrollment, .attested,
                 .protectSignaturesBehind, .protectAgentBehind, .protectDisconnected: return 0
            case .protectMatched, .securityCloudMatched: return 50
            case .mobileOSCurrent, .mobilePasscode, .mobileSupervised,
                 .mobileDataProtection: return 50
            case .stability:     return 40
            case .compliance:    return 40
            case .fileVault, .sip, .firewall, .gatekeeper: return 60
            case .osCurrent:     return 30
            case .edrAgent:      return 70
            case .agent:         return 50
            case .stale:         return 0
            case .patch:         return 40
            case .securityScore: return 60
            case .mobilePlatform(_, let figure): return figure.metric.minY
            }
        }
        var maxY: Double {
            if case .mobilePlatform(_, let figure) = self { return figure.metric.maxY }
            switch self {
            case .activeDevices, .managedDevices, .mobileManaged, .protectComputers,
                 .securityCloudDevices: return 1000
            case .stale, .mobileStale, .protectOpenAlerts, .securityCloudHighRisk,
                 .securityCloudMediumRisk, .jamfProNotifications, .lapsPending, .adeSyncFailing,
                 .appInstallersAtLevel, .patchPoliciesAtLevel,
                 .protectSignaturesBehind, .protectAgentBehind, .protectDisconnected: return 60
            case .serverCredentialSoonestDays: return 90
            case .mobileJailbroken: return 10
            default:             return 100
            }
        }
        /// The in-app colour; `ChartPalette` holds the metric's colour on every screen and report.
        var colorHex: UInt32 { ChartPalette.hex(forMetric: self, scheme: .dark) }
    }

    /// Composite fleet-stability score: compliance 0.4 + patch 0.4 +
    /// stale-device pressure 0.2, with drop-missing-and-renormalize weighting
    /// (the same approach as `SecurityScoreCalculator`). Tenants without a
    /// compliance source — the common jamf-cli-only case — still get a
    /// comparable index from patch + stale instead of a permanent "—".
    ///
    /// Returns nil only when both compliance and patch are unavailable;
    /// stale pressure alone is not a meaningful stability signal.
    static func stabilityIndex(
        compliancePct: Double?,
        patchPct: Double?,
        staleCount: Int?,
        totalDevices: Int
    ) -> Double? {
        guard compliancePct != nil || patchPct != nil else { return nil }

        var components: [(value: Double, weight: Double)] = []
        // Unknown is not fresh: an unmeasured fleet must not contribute a
        // perfect stale score — the component drops and the rest renormalize.
        if let stalePct = StaleAgeCounts.share(stale: staleCount, of: totalDevices) {
            components.append((100 - stalePct, 0.2))
        }
        if let compliancePct { components.append((compliancePct, 0.4)) }
        if let patchPct { components.append((patchPct, 0.4)) }

        let totalWeight = components.reduce(0) { $0 + $1.weight }
        let raw = components.reduce(0) { $0 + $1.value * ($1.weight / totalWeight) }
        return min(max(raw, 0), 100)
    }

    /// Human-readable description of which components feed the stability
    /// index, for the metric detail page. Nil when the index itself is nil.
    ///
    /// When `compliancePct` is present and `complianceIsProxy` is true, appends
    /// a note that the compliance component is a 4-control proxy rather than a
    /// real mSCP failure-count source, so operators understand the index is
    /// partially estimated.
    static func stabilityBasis(
        compliancePct: Double?,
        patchPct: Double?,
        complianceIsProxy: Bool? = nil,
        staleMeasured: Bool = true
    ) -> String? {
        // Each note is a whole sentence; the sentences are joined, never spliced into one.
        let proxyNote: [String] = compliancePct != nil && complianceIsProxy == true
            ? [L("Compliance component is a 4-control proxy — configure a Compliance EA for true mSCP data.")]
            : []
        let staleNote: [String] = staleMeasured
            ? [] : [L("Stale-device pressure not measured (no device-compliance snapshot).")]
        let sentences: [String]
        switch (compliancePct != nil, patchPct != nil) {
        case (true, true):
            sentences = [L("Composite of compliance, patch posture, and stale-device pressure.")]
                + proxyNote + staleNote
        case (false, true):
            sentences = [L("Composite of patch posture and stale-device pressure (compliance not collected).")]
                + staleNote
        case (true, false):
            sentences = [L("Composite of compliance and stale-device pressure (patch data not collected).")]
                + proxyNote + staleNote
        case (false, false):
            return nil
        }
        return sentences.joined(separator: " ")
    }

    var id: String { metric.rawValue }
    let metric: Metric
    let values: [Double]
}

extension DailySummary {
    var stabilityIndex: Double? {
        TrendSeries.stabilityIndex(
            compliancePct: compliancePct,
            patchPct: patchPct,
            staleCount: staleCount,
            totalDevices: totalDevices
        )
    }

    /// The Macs in contact within the day's recorded `stale_device_days` and with a Jamf binary
    /// (`StaleRule.isActive`), from its `staleAges`. A day with no such ages (written before the
    /// active verdict, or damaged) has only `totalDevices` minus `staleCount`: every Mac that
    /// was not stale, which also counts a Mac with no date, a date in the future or no Jamf
    /// binary. `activeDefinition` says which. Nil when staleness is unmeasured (device-compliance
    /// never collected); never falls back to `totalDevices`, which would overstate. The
    /// fallback is clamped at zero to guard against mixed-day snapshots where `staleCount`
    /// briefly exceeds `totalDevices`.
    var activeDeviceCount: Int? {
        guard let staleCount else { return nil }
        return datedActive ?? max(totalDevices - staleCount, 0)
    }

    /// Which count `activeDeviceCount` is for this day.
    var activeDefinition: ActiveDefinition {
        datedActive == nil ? .notStale : .dated
    }

    /// Whether `activeDeviceCount` is the older count, every Mac that was not stale.
    var activeCountIsOlder: Bool { activeDeviceCount != nil && activeDefinition == .notStale }

    /// The rule to word beside this day's stale and Active counts: the one they were measured
    /// under (`staleRule`, the check-in alone when the configured basis needed a `computers`
    /// snapshot the run lacked), else `configured` for a day that records none. A label that
    /// names the configured rule beside a count read from a day states dates the count did not
    /// use (`StaleRule.applied` is the same seam for the score's factor).
    func countedRule(orElse configured: StaleRule) -> StaleRule {
        staleRule?.rule ?? configured
    }

    /// The Macs counted neither active nor stale: no usable date, a date in the future, or no
    /// Jamf binary. Nil on a day that cannot say, which shows nothing rather than "0".
    var unagedMacs: Int? {
        guard activeDefinition == .dated, let days = staleRule?.days else { return nil }
        return staleAges?.unaged(atDays: days)
    }

    /// `staleAges`' active count at the recorded threshold, when it can answer, agrees with
    /// the recorded stale count (a damaged bucket would read as an empty fleet otherwise). It
    /// may exceed `totalDevices`: the two come from different sources.
    private var datedActive: Int? {
        guard let staleCount, let days = staleRule?.days, let ages = staleAges,
              ages.count(atDays: days) == staleCount else { return nil }
        return ages.active(atDays: days)
    }
}

/// What a day's Active count was measured as: `dated` counts the Macs with a date within the
/// stale days and a Jamf binary; `notStale` counts every Mac that was not stale.
enum ActiveDefinition: String, Sendable {
    case dated
    case notStale
}

// MARK: - Trend range

/// The agent and baseline names config.yaml lists, in its order: what every screen numbers
/// look-alike names from.
struct ConfiguredNames: Sendable, Equatable {
    var agents: [String] = []
    var baselines: [String] = []
}

extension ConfiguredNames {
    init(config: ReportConfig?) {
        agents = (config?.securityAgents ?? []).map(\.name)
        baselines = (config?.compliance?.resolvedBaselines ?? []).map(\.name)
    }
}

/// What a metric's name depends on besides the metric (`TrendSeries.Metric.displayLabel(_:)`).
struct MetricLabelInputs: Equatable, Sendable {
    var benchmarkLabel: String?
    var edrAgentName: String?
    var complianceIsProxy: Bool
    var staleDays: Int?
    var agentNames: [String] = []

    /// One label per agent name, numbered in the order of `agentNames` (config.yaml's), so two
    /// long names that read alike once cut stay apart and every screen gives an agent the same
    /// number. A name is numbered trimmed, and another spelling of an agent listed before it (a
    /// space around it, another case) is that agent, as `WorkspaceStore.agentMetrics` counts it:
    /// it takes the agent's label and no number of its own. Both the spelling in the list and
    /// its trimmed form are keys, since some callers hold one and some the other.
    static func agentLabels(agentNames: [String]) -> [String: String] {
        let agents = distinctAgents(agentNames).map(SecurityScoreInputs.agentKey)
        let numbered = ConfigSchema.distinctDisplayTexts(agents)
        let firstOfKey = Dictionary(
            agents.map { (agentIdentity($0), $0) }, uniquingKeysWith: { first, _ in first })
        let spellings = agentNames + agentNames.map(SecurityScoreInputs.agentKey)
        return Dictionary(
            spellings.compactMap { name in
                firstOfKey[agentIdentity(name)].flatMap { numbered[$0] }.map { (name, $0) }
            }, uniquingKeysWith: { first, _ in first })
    }

    /// One label per mSCP baseline listed side by side, numbered as `agentLabels` numbers
    /// agents. Only the outer spaces are folded: another case is another row, with its own
    /// columns, and is shown as written.
    static func baselineLabels(names: [String]) -> [String: String] {
        let trimmed = names.map(SecurityScoreInputs.agentKey).filter { !$0.isEmpty }
        let numbered = ConfigSchema.distinctDisplayTexts(trimmed)
        return Dictionary(
            (names + trimmed).compactMap { name in
                numbered[SecurityScoreInputs.agentKey(name)].map { (name, $0) }
            }, uniquingKeysWith: { first, _ in first })
    }

    /// What makes two `security_agents` names one agent: the name trimmed, in any case.
    static func agentIdentity(_ name: String) -> String {
        SecurityScoreInputs.agentKey(name).lowercased()
    }

    /// `names` with each agent once, the first spelling kept, in order: an entry that is another
    /// spelling of an agent listed before it is dropped, and so is one with no name.
    static func distinctAgents(_ names: [String]) -> [String] {
        var seen = Set<String>()
        return names.filter {
            let identity = agentIdentity($0)
            return !identity.isEmpty && seen.insert(identity).inserted
        }
    }
}

enum TrendRange: String, CaseIterable, Identifiable, Sendable {
    case w4 = "W4", w12 = "W12", w26 = "W26", w52 = "W52", all = "All"
    var id: String { rawValue }

    /// The range as drawn on a picker. The raw value is what is stored and compared, so only
    /// "All" is a word to translate; "W4" and the other week counts are written the same everywhere.
    var label: String { LShown(rawValue) }

    /// What VoiceOver says for the range, where the drawn "W4" would be read letter by letter.
    var spokenLabel: String {
        switch self {
        case .w4: L("4 weeks")
        case .w12: L("12 weeks")
        case .w26: L("26 weeks")
        case .w52: L("52 weeks")
        case .all: L("All")
        }
    }
}

// MARK: - Sheet grouping for custom template selection

/// Groups report sheets into logical categories for the custom template picker.
struct CustomSheetGroup: Sendable {
    let name: String
    let sheets: [SheetID]

    /// All sheet groups organized by functional area.
    /// Order matches the sidebar grouping in the main app for consistency. Together they
    /// list every `SheetID` once; a test holds that when a sheet is added.
    static var allGroups: [CustomSheetGroup] {
        [
            CustomSheetGroup(name: L("Executive"), sheets: [
                .executiveSummary,
                .cover,
                .fleetOverview,
                .auditSummary,
            ]),
            CustomSheetGroup(name: L("Posture"), sheets: [
                .securityPosture,
                .compliancePosture,
                .deviceCompliance,
                .mscpCompliance,
                .complianceTrend,
            ]),
            CustomSheetGroup(name: L("Operations"), sheets: [
                .patchCompliance,
                .patchFailures,
                .patchSummaryDashboard,
                .patchVelocity,
                .patchVersionHistory,
                .updateStatus,
                .updateFailures,
                .policyHealth,
                .profileStatus,
                .mobileConfigProfiles,
                .eaCoverage,
                .eaDefinitions,
                .ddmStatus,
                .ddmDeviceStatus,
                .mdmCommandHealth,
                .blueprintStatus,
            ]),
            CustomSheetGroup(name: L("Fleet"), sheets: [
                .inventorySummary,
                .hardwareModels,
                .mobileFleetSummary,
                .mobileInventory,
                .mobileSupervisionStatus,
                .checkinHealth,
                .managementHealth,
                .activeDevices,
                .fleetDrift,
                .groupHygiene,
                .smartGroups,
                .environmentStats,
            ]),
            CustomSheetGroup(name: L("Security"), sheets: [
                .deviceSecurityState,
                .protectOverview,
                .protectAlerts,
                .protectComputers,
                .protectPlans,
                .protectSettings,
                .protectThreatOverview,
            ]),
            CustomSheetGroup(name: L("System"), sheets: [
                .osCurrency,
                .appStatus,
                .softwareInstalls,
                .packageLifecycle,
                .complianceDevices,
                .complianceRules,
                .serverAdminHealth,
                .deploymentHealth,
                .managementSettings,
                .actionLogs,
            ]),
        ]
    }
}
