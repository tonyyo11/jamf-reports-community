import Foundation

// MARK: - Security report
// `jamf-cli pro report security --output json`
// Returns an array of typed section envelopes.

/// Top-level item from `pro report security --output json`.
enum SecurityReportItem: Decodable, Sendable {
    case summary(SecuritySummary)
    case osVersion(SecurityOSVersion)
    case device(SecurityDevice)
    case unknown

    private enum CodingKeys: String, CodingKey { case section }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let section = try container.decodeIfPresent(String.self, forKey: .section) ?? ""
        switch section {
        case "summary":
            self = .summary(try SecuritySummary(from: decoder))
        case "os_version":
            self = .osVersion(try SecurityOSVersion(from: decoder))
        case "device":
            self = .device(try SecurityDevice(from: decoder))
        default:
            self = .unknown
        }
    }
}

/// `section == "summary"` data block from the security report.
struct SecuritySummary: Decodable, Sendable {
    let section: String
    let data: SecuritySummaryData
}

struct SecuritySummaryData: Decodable, Sendable {
    let totalDevices: Int?
    let fileVaultEncrypted: Int?
    let fileVaultEncryptedPct: String?
    let gatekeeperEnabled: Int?
    let sipEnabled: Int?
    let firewallEnabled: Int?

    private enum CodingKeys: String, CodingKey {
        case totalDevices = "total_devices"
        case fileVaultEncrypted = "filevault_encrypted"
        case fileVaultEncryptedPct = "filevault_encrypted_pct"
        case gatekeeperEnabled = "gatekeeper_enabled"
        case sipEnabled = "sip_enabled"
        case firewallEnabled = "firewall_enabled"
    }

    /// An out-of-range count reads as unreported (nil); see `boundedCountIfPresent`.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        totalDevices = try c.boundedCountIfPresent(forKey: .totalDevices)
        fileVaultEncrypted = try c.boundedCountIfPresent(forKey: .fileVaultEncrypted)
        fileVaultEncryptedPct = try c.decodeIfPresent(String.self, forKey: .fileVaultEncryptedPct)
        gatekeeperEnabled = try c.boundedCountIfPresent(forKey: .gatekeeperEnabled)
        sipEnabled = try c.boundedCountIfPresent(forKey: .sipEnabled)
        firewallEnabled = try c.boundedCountIfPresent(forKey: .firewallEnabled)
    }
}

/// `section == "os_version"` row from the security report.
struct SecurityOSVersion: Decodable, Sendable {
    let section: String
    let osVersion: String
    let count: Int
    let pct: String

    private enum CodingKeys: String, CodingKey {
        case section
        case osVersion = "os_version"
        case count, pct
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        section = try c.decode(String.self, forKey: .section)
        osVersion = try c.decode(String.self, forKey: .osVersion)
        count = try c.boundedCount(forKey: .count)
        pct = try c.decode(String.self, forKey: .pct)
    }
}

/// `section == "device"` row from the security report. v1.7+ flattens
/// per-device control fields onto the row; v1.6 nested them under `data`.
/// All new fields are optional and decode-if-present for cross-version
/// compatibility — older fixtures and tenants that only emit `data: {}`
/// continue to decode cleanly.
struct SecurityDevice: Decodable, Sendable {
    let section: String
    let name: String?
    let serial: String?
    let data: [String: AnyCodable]?
    let osVersion: String?
    let fileVault: String?
    let sip: String?
    let firewall: Bool?
    let gatekeeper: String?

    private enum CodingKeys: String, CodingKey {
        case section, name, serial, data
        case osVersion = "os_version"
        case fileVault = "filevault"
        case sip, firewall, gatekeeper
    }
}

// MARK: - Policy status
// `jamf-cli pro report policy-status --output json`

struct PolicyStatusReport: Decodable, Sendable {
    let summary: PolicyStatusSummary
    let configFindings: [PolicyFinding]

    private enum CodingKeys: String, CodingKey {
        case summary
        case configFindings = "config_findings"
    }
}

struct PolicyStatusSummary: Decodable, Sendable {
    let totalPolicies: Int
    let enabled: Int
    let disabled: Int
    let configFindings: Int
    let warnings: Int
    let info: Int

    private enum CodingKeys: String, CodingKey {
        case totalPolicies = "total_policies"
        case enabled, disabled
        case configFindings = "config_findings"
        case warnings, info
    }
}

extension PolicyStatusSummary {
    /// Counts outside the allowed range refuse the document (`boundedCount`); an extension keeps
    /// the memberwise initialiser the demo data uses.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        totalPolicies = try c.boundedCount(forKey: .totalPolicies)
        enabled = try c.boundedCount(forKey: .enabled)
        disabled = try c.boundedCount(forKey: .disabled)
        configFindings = try c.boundedCount(forKey: .configFindings)
        warnings = try c.boundedCount(forKey: .warnings)
        info = try c.boundedCount(forKey: .info)
    }
}

struct PolicyFinding: Decodable, Sendable, Identifiable {
    let severity: String
    let policy: String
    let policyId: String
    let check: String
    let detail: String

    // Use a combination of policyId and check as unique identifier
    var id: String {
        "\(policyId)-\(check)"
    }

    private enum CodingKeys: String, CodingKey {
        case severity, policy
        case policyId = "policy_id"
        case check, detail
    }
}

// MARK: - Patch status
// `jamf-cli pro report patch-status --output json`

struct PatchStatusRow: Decodable, Sendable, Identifiable, Equatable {
    let title: String
    let id: String
    /// Devices on the latest version (v1.14+ shape).
    let onLatest: Int
    /// Devices on other versions.
    let onOther: Int
    let total: Int
    let latest: String
    let compliancePct: String

    private enum CodingKeys: String, CodingKey {
        case title, id
        case onLatest = "on_latest"
        case onOther = "on_other"
        case total, latest
        case compliancePct = "compliance_pct"
    }
}

// MARK: - Patch scan failures
// `jamf-cli pro report patch-status --scan-failures --output json`

struct PatchFailureRow: Decodable, Sendable, Identifiable, Equatable {
    let policy: String
    let policyId: String
    let device: String
    let deviceId: String
    let statusDate: String
    let attempt: Int?
    let lastAction: String
    let serial: String
    let osVersion: String
    let username: String
    /// Index of the row in the array it was decoded from. A `var` with a default
    /// keeps the memberwise initialiser source-compatible.
    var position: Int = 0

    /// One row per failing device and patch policy. `attempt` stays out of the
    /// identity: it rises as Jamf retries, so the same failure would read as a
    /// different row from one scan to the next. A row missing either id would read
    /// "-" or "-42" and collapse with its neighbours in a SwiftUI table, so it is
    /// told apart by its other fields and position.
    var id: String {
        guard !deviceId.isEmpty, !policyId.isEmpty else {
            return "no-id-\(position)-\(device)-\(policy)-\(statusDate)-\(serial)"
        }
        return "\(deviceId)-\(policyId)"
    }

    private enum CodingKeys: String, CodingKey {
        case policy
        case policyId = "policy_id"
        case device
        case deviceId = "device_id"
        case statusDate = "status_date"
        case attempt
        case lastAction = "last_action"
        case serial
        case osVersion = "os_version"
        case username
    }
}

extension PatchFailureRow {
    /// jamf-cli writes `attempt` as text ("3") on 1.28 and 1.29; the numeric
    /// form the fixtures were written from is accepted too. A strict `Int`
    /// made the whole failures array undecodable on a real server (2.8.0 field pass).
    /// Every other field is read as leniently: one row with a numeric id or no
    /// username must cost that field, not the whole array.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func text(_ key: CodingKeys) -> String {
            (try? c.decodeIfPresent(AnyCodable.self, forKey: key))?.stringValue ?? ""
        }
        policy = text(.policy)
        policyId = text(.policyId)
        device = text(.device)
        deviceId = text(.deviceId)
        statusDate = text(.statusDate)
        attempt = (try? c.decodeIfPresent(AnyCodable.self, forKey: .attempt))?.intValue
        lastAction = text(.lastAction)
        serial = text(.serial)
        osVersion = text(.osVersion)
        username = text(.username)
        position = decoder.codingPath.last?.intValue ?? 0
    }
}

// MARK: - Update status
// `jamf-cli pro report update-status --output json`

struct UpdateStatusReport: Decodable, Sendable {
    let total: Int
    let statusSummary: [UpdateStatusCount]
    let planTotal: Int?
    let planStateSummary: [UpdateStateCount]?

    private enum CodingKeys: String, CodingKey {
        case total
        case statusSummary = "status_summary"
        case planTotal = "plan_total"
        case planStateSummary = "plan_state_summary"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        total = try c.boundedCount(forKey: .total)
        statusSummary = try c.decode([UpdateStatusCount].self, forKey: .statusSummary)
        planTotal = try c.boundedCountIfPresent(forKey: .planTotal)
        planStateSummary = try c.decodeIfPresent([UpdateStateCount].self, forKey: .planStateSummary)
    }
}

struct UpdateStatusCount: Decodable, Sendable {
    let status: String
    let count: Int

    private enum CodingKeys: String, CodingKey { case status, count }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        status = try c.decode(String.self, forKey: .status)
        count = try c.boundedCount(forKey: .count)
    }
}

struct UpdateStateCount: Decodable, Sendable {
    let state: String
    let count: Int

    private enum CodingKeys: String, CodingKey { case state, count }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        state = try c.decode(String.self, forKey: .state)
        count = try c.boundedCount(forKey: .count)
    }
}

// MARK: - Update failures
// `jamf-cli pro report update-status --scan-failures --output json`

struct UpdateFailuresReport: Decodable, Sendable {
    let total: Int
    let statusSummary: [UpdateStatusCount]
    let errorDevices: [UpdateErrorDevice]
    let planTotal: Int?
    let planStateSummary: [UpdateStateCount]?
    let failedPlans: [UpdateFailedPlan]

    private enum CodingKeys: String, CodingKey {
        case total
        case statusSummary = "status_summary"
        case errorDevices = "error_devices"
        case planTotal = "plan_total"
        case planStateSummary = "plan_state_summary"
        case failedPlans = "failed_plans"
    }

    /// jamf-cli marshals an empty Go slice as `null`, and a real server's scan has printed
    /// `"error_devices": null` on every run (a strict array made the whole scan
    /// undecodable and the screen read it as a summary: "Failure scan not run").
    /// At least one of the two failure keys must be present, null or not — that
    /// is what tells a scan from a summary-only snapshot.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        guard c.contains(.errorDevices) || c.contains(.failedPlans) else {
            throw DecodingError.keyNotFound(
                CodingKeys.failedPlans,
                .init(codingPath: c.codingPath, debugDescription: "not a --scan-failures document"))
        }
        total = try c.boundedCount(forKey: .total)
        statusSummary = try c.decodeIfPresent(
            [UpdateStatusCount].self, forKey: .statusSummary) ?? []
        errorDevices = try c.decodeIfPresent(
            [UpdateErrorDevice].self, forKey: .errorDevices) ?? []
        planTotal = try c.boundedCountIfPresent(forKey: .planTotal)
        planStateSummary = try c.decodeIfPresent(
            [UpdateStateCount].self, forKey: .planStateSummary)
        failedPlans = try c.decodeIfPresent(
            [UpdateFailedPlan].self, forKey: .failedPlans) ?? []
    }
}

struct UpdateErrorDevice: Decodable, Sendable, Identifiable {
    let name: String
    let serial: String
    let deviceType: String
    let osVersion: String
    let username: String
    let status: String
    let productKey: String
    let updated: String

    // One device can appear once per product; a bare serial collides.
    var id: String { "\(serial)|\(name)|\(productKey)|\(status)|\(updated)" }

    private enum CodingKeys: String, CodingKey {
        case name, serial
        case deviceType = "device_type"
        case osVersion = "os_version"
        case username, status
        case productKey = "product_key"
        case updated
    }
}

struct UpdateFailedPlan: Decodable, Sendable, Identifiable {
    let name: String
    let serial: String
    let deviceType: String
    let osVersion: String
    let username: String
    let state: String
    let action: String
    let version: String
    let error: String
    let lastEvent: String

    // failed_plans is one row per PLAN; a device with many plans shares a serial.
    var id: String { "\(serial)|\(name)|\(version)|\(state)|\(action)|\(lastEvent)" }

    private enum CodingKeys: String, CodingKey {
        case name, serial
        case deviceType = "device_type"
        case osVersion = "os_version"
        case username, state, action, version, error
        case lastEvent = "last_event"
    }
}

// MARK: - Overview row
// `jamf-cli pro overview --output json`

struct OverviewRow: Decodable, Sendable {
    let section: String
    let resource: String
    let value: AnyCodable?
    let status: String?
}

// MARK: - Inventory summary
// `jamf-cli pro report inventory-summary --output json`

struct InventorySummaryRow: Decodable, Sendable {
    let osVersion: String
    let count: Int

    private enum CodingKeys: String, CodingKey {
        case osVersion = "os_version"
        case count
    }

    /// A count outside 0...`maxSummaryNumber` (a planted snapshot) refuses the whole list, so
    /// callers read no inventory summary instead of summing toward overflow.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        osVersion = try c.decode(String.self, forKey: .osVersion)
        count = try c.boundedCount(forKey: .count)
    }

    init(osVersion: String, count: Int) {
        self.osVersion = osVersion
        self.count = count
    }
}

// MARK: - Device compliance
// `jamf-cli pro report device-compliance --output json`

struct DeviceComplianceRow: Decodable, Sendable {
    let name: String?
    let serial: String?
    let managed: Bool?
    let stale: Bool?
    /// Legacy key. Current jamf-cli emits `days_since_contact` instead; kept as
    /// a fallback for older snapshots.
    let daysSinceCheckin: Int?
    /// Current jamf-cli key: days since the device last contacted Jamf. Arrives
    /// as a String ("4160") in production but tolerated as a number too (matches
    /// CoreDashboard's `days_since_contact` precedence).
    let daysSinceContact: Int?
    /// The Jamf ID, when the row carries one (current jamf-cli rows do not).
    let jamfID: String?
    /// The last check-in as jamf-cli wrote it (`last_contact`).
    let lastContact: String?
    /// `os_version`; blank on a Mac that has never sent inventory.
    let osVersion: String?

    /// A Mac that has never sent inventory (`NeverInventoried`) and has no check-in date.
    var isNeverInventoried: Bool {
        NeverInventoried.isNeverInventoried(osVersion: osVersion)
            && (lastContact ?? "").trimmingCharacters(in: .whitespaces).isEmpty
            && daysSinceContact == nil && daysSinceCheckin == nil
    }

    private enum CodingKeys: String, CodingKey {
        case name, serial, managed, stale
        case osVersion = "os_version"
        case daysSinceCheckin = "days_since_checkin"
        case daysSinceContact = "days_since_contact"
        case id, jamfID = "jamf_id", deviceID = "device_id"
        case lastContact = "last_contact"
        case lastCheckin = "last_checkin"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decodeIfPresent(String.self, forKey: .name)
        serial = try c.decodeIfPresent(String.self, forKey: .serial)
        managed = try c.decodeIfPresent(Bool.self, forKey: .managed)
        stale = try c.decodeIfPresent(Bool.self, forKey: .stale)
        osVersion = (try? c.decodeIfPresent(String.self, forKey: .osVersion)) ?? nil
        // Tolerant int decode: both keys can arrive as String or number across
        // jamf-cli versions (reuses AnyCodable.intValue like other decoders here).
        daysSinceCheckin = try c.decodeIfPresent(AnyCodable.self, forKey: .daysSinceCheckin)?.intValue
        daysSinceContact = try c.decodeIfPresent(AnyCodable.self, forKey: .daysSinceContact)?.intValue
        // Neither read can fail the row: a value of another type is no ID and no date.
        jamfID = [CodingKeys.id, .jamfID, .deviceID].lazy
            .compactMap { (try? c.decodeIfPresent(AnyCodable.self, forKey: $0))??.intValue }
            .first.map(String.init)
        lastContact = [CodingKeys.lastContact, .lastCheckin].lazy
            .compactMap { (try? c.decodeIfPresent(String.self, forKey: $0)) ?? nil }
            .first { !$0.isEmpty }
    }

    /// Resolved day count, preferring the current `days_since_contact` key and
    /// falling back to the legacy `days_since_checkin`.
    var resolvedDaysSinceContact: Int? { daysSinceContact ?? daysSinceCheckin }

    /// Whether the device is stale: more than `threshold` days since its last contact, so a
    /// Mac at exactly `threshold` days is not. Uses the resolved day count when present;
    /// otherwise falls back to the server-side `stale` flag (coarser ~90-100d cadence, but
    /// honest when no day count is emitted). This is `isStale(_:computers:)` on the default
    /// basis, the last check-in alone.
    func isStale(atDays threshold: Int, judging: JudgingDate) -> Bool {
        isStale(StaleRule(days: threshold), computers: nil, judging: judging)
    }

    /// What the stale rule reads from this row. A row carries only the check-in day count, so
    /// the inventory and contact dates come from the `computers` snapshot's Mac with the same
    /// Jamf ID, else the same serial. A row `computers` cannot place counts its check-in alone.
    func staleInputs(
        _ rule: StaleRule, computers: ComputerDateIndex?
    ) -> StaleInputs {
        var inputs = StaleInputs(checkInDays: resolvedDaysSinceContact, flag: stale == true)
        // A Mac that never checked in has no date to age: it reads as never, as on Computers,
        // not as jamf-cli's "not stale".
        inputs.carriesDates = isNeverInventoried
        guard rule.needsComputers, let match = computers?.match(jamfID: jamfID, serial: serial)
        else { return inputs }
        inputs.checkIn = match.checkIn
        inputs.inventory = match.inventory
        inputs.contact = match.contact
        inputs.carriesDates = true
        return inputs
    }

    /// Whether the device is stale under `rule`. `computers` is read only when the rule counts
    /// the inventory or contact date.
    func isStale(
        _ rule: StaleRule, computers: ComputerDateIndex?, judging: JudgingDate
    ) -> Bool {
        rule.isStale(staleInputs(rule, computers: computers), judging: judging)
    }

    func staleAge(
        _ rule: StaleRule, computers: ComputerDateIndex?, judging: JudgingDate
    ) -> StaleAge? {
        rule.age(of: staleInputs(rule, computers: computers), judging: judging)
    }

    /// Whether this is a Mac `BinaryMissing` describes: it never checked in (no check-in date in
    /// `computers`, no day count, no last contact on the row) and Jamf reports it unmanaged or
    /// never inventoried. False without a `computers` match, because only a source that dates
    /// every Mac can say a Mac never checked in. `DeviceInventoryRecord.isBinaryMissing` is the
    /// same rule on the Devices list, so the card and the list agree, and the managed state is
    /// judged as that record judges it (`unmanagedInAnySource`): unmanaged by either the
    /// `computers` text or this row's flag (`BinaryMissing.settled`). The
    /// never-inventoried state is the row's own: `computers` carries it only for the sheets that
    /// ask for it.
    func isBinaryMissing(computers: ComputerDateIndex?) -> Bool {
        guard let match = computers?.match(jamfID: jamfID, serial: serial) else { return false }
        return BinaryMissing.isMissing(
            managedState: managedState(computersText: match.managedFlag.text),
            neverCheckedIn: match.checkIn == nil && resolvedDaysSinceContact == nil
                && (lastContact ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            neverInventoried: isNeverInventoried)
    }

    private func managedState(computersText: String) -> String {
        BinaryMissing.settled(computersText, managed.map { $0 ? "true" : "false" } ?? "")
    }

    /// Whether the Mac is in contact under `rule` (`StaleRule.isActive`): the verdict the
    /// workbook and the score's `checked_in` factor ask, as the daily summary's ages answer it.
    func isActive(
        _ rule: StaleRule, computers: ComputerDateIndex?, judging: JudgingDate
    ) -> Bool {
        rule.isActive(
            staleInputs(rule, computers: computers),
            binaryMissing: isBinaryMissing(computers: rule.needsComputers ? computers : nil),
            judging: judging)
    }
}

// MARK: - EA results
// `jamf-cli pro report ea-results --all --output json`

struct EAResultRow: Decodable, Sendable {
    let computerId: String?
    let computerName: String?
    let serial: String?
    let eaId: String?
    let eaName: String?
    /// Alternate shape: some jamf-cli versions emit a `device` field (device
    /// name) instead of computer_id/serial. Decoded so per-device joins
    /// (risk-factor security-agent checks) work against both shapes.
    let device: String?
    let value: AnyCodable?

    private enum CodingKeys: String, CodingKey {
        case computerId = "computer_id"
        case computerName = "computer_name"
        case serial
        case eaId = "ea_id"
        case eaName = "ea_name"
        case device
        case value
    }
}

extension EAResultRow {
    /// Decode an `ea-results` snapshot, tolerating the shapes jamf-cli has emitted
    /// across versions: a bare `[EAResultRow]` array, or an envelope object with a
    /// `results` / `nodes` / `data` array. Both shapes are salvaged when truncated
    /// mid-record (see `salvageTruncatedArray` / `salvageTruncatedEnvelope`). On no
    /// match, `rows` is nil and `reason` carries a PII-SAFE structural summary
    /// (top-level kind + first-element KEYS, never values) so a new shape shows up
    /// in the log instead of silently producing an empty/garbled compliance chart.
    static func decodeSnapshot(_ data: Data) -> (rows: [EAResultRow]?, reason: String) {
        let decoder = JSONDecoder()
        if let rows = try? decoder.decode([EAResultRow].self, from: data.nullAsEmptyList) {
            return (rows, firstNonWhitespaceByte(data) == UInt8(ascii: "{") ? "envelope" : "array")
        }
        // Before the salvage below, which would call the page a file cut off mid-record.
        if data.isOnePageOfALongerList { return (nil, "one page of a longer list") }
        struct Envelope: Decodable {
            let results: [EAResultRow]?
            let nodes: [EAResultRow]?
            let data: [EAResultRow]?
            let totalCount: Int?
        }
        if let env = try? decoder.decode(Envelope.self, from: data),
           let r = env.results ?? env.nodes ?? env.data {
            if let total = env.totalCount, total > r.count {
                return (nil, "one page of a longer list")
            }
            return (r, "envelope")
        }
        // Truncated mid-record at 16KB pipe boundaries (old reader bug) fails
        // whole-payload decode; salvage everything up to the last complete
        // top-level row, whichever shape (bare array or envelope) it is.
        if let salvaged = salvageTruncatedArray(data) {
            return salvaged
        }
        if let salvaged = salvageTruncatedEnvelope(data) {
            return salvaged
        }
        return (nil, structuralSummary(data))
    }

    /// Recovers rows from a bare `[EAResultRow]` array truncated mid-element by
    /// trimming to the end of the last complete top-level object and closing the
    /// array. Bare-array shapes only; nil if the payload isn't an unclosed array.
    private static func salvageTruncatedArray(_ data: Data) -> (rows: [EAResultRow]?, reason: String)? {
        guard firstNonWhitespaceByte(data) == UInt8(ascii: "[") else { return nil }
        guard let lastEnd = lastDepth1ObjectEnd(data) else { return nil }
        var slice = data.subdata(in: data.startIndex ..< (data.startIndex + lastEnd + 1))
        slice.append(UInt8(ascii: "]"))
        guard let rows = try? JSONDecoder().decode([EAResultRow].self, from: slice) else { return nil }
        // Announce at the source: consumers only log `reason` on failure, so a
        // salvaged partial day would otherwise read as a complete one.
        AppLogger.platform.notice(
            "EAResultRow.decodeSnapshot: salvaged \(rows.count, privacy: .public) rows from truncated array (\(data.count, privacy: .public) bytes) — partial snapshot, counts may understate the fleet"
        )
        return (rows, "salvaged \(rows.count) rows from truncated array (\(data.count) bytes)")
    }

    /// Recovers rows from an envelope object (`{"results": [...]}` / `"nodes"` /
    /// `"data"`, matching the intact-envelope decode above) truncated mid-element
    /// or missing its closing brace. Locates the array opened by whichever known
    /// envelope key appears at the object's top level, then re-runs the SAME
    /// last-complete-element scan `salvageTruncatedArray` uses — starting the scan
    /// at that array's own opening `[` re-bases the depth count so the "depth == 1
    /// closes a top-level element" invariant `lastDepth1ObjectEnd` assumes holds
    /// exactly as it does for a bare array, even though the array here sits one
    /// level deeper than the document root. Envelope shapes only; nil if the
    /// payload isn't an object, or none of the known keys' arrays were reached
    /// before truncation.
    private static func salvageTruncatedEnvelope(_ data: Data) -> (rows: [EAResultRow]?, reason: String)? {
        guard firstNonWhitespaceByte(data) == UInt8(ascii: "{") else { return nil }
        guard let (key, arrayStart) = envelopeArrayStart(data) else { return nil }
        let arraySlice = data.subdata(in: (data.startIndex + arrayStart) ..< data.endIndex)
        guard let lastEnd = lastDepth1ObjectEnd(arraySlice) else { return nil }
        var slice = arraySlice.subdata(in: arraySlice.startIndex ..< (arraySlice.startIndex + lastEnd + 1))
        slice.append(UInt8(ascii: "]"))
        guard let rows = try? JSONDecoder().decode([EAResultRow].self, from: slice) else { return nil }
        AppLogger.platform.notice(
            "EAResultRow.decodeSnapshot: salvaged \(rows.count, privacy: .public) rows from truncated envelope (\(key, privacy: .public)) (\(data.count, privacy: .public) bytes) — partial snapshot, counts may understate the fleet"
        )
        return (rows, "salvaged \(rows.count) rows from truncated envelope (\(key)) (\(data.count) bytes)")
    }

    /// Locates the array value of whichever known envelope key (`results` /
    /// `nodes` / `data`) appears at the top level of an object payload, tracking
    /// string/escape state the same way `lastDepth1ObjectEnd` does. A string that
    /// closes while `depth == 1` (directly inside the outer `{}`) is checked
    /// against the key set; if the next non-whitespace bytes are `:` then `[`,
    /// that `[`'s offset is recorded for the matching key. Priority mirrors the
    /// intact-envelope decode (`results` over `nodes` over `data`); nil if none of
    /// the keys' arrays were reached before the payload ends.
    private static func envelopeArrayStart(_ data: Data) -> (key: String, index: Int)? {
        let keys: Set<String> = ["results", "nodes", "data"]
        var found: [String: Int] = [:]
        var depth = 0
        var inString = false
        var escaped = false
        var stringStart = 0
        data.withUnsafeBytes { (buf: UnsafeRawBufferPointer) in
            func isWhitespace(_ b: UInt8) -> Bool {
                b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0D
            }
            var i = 0
            while i < buf.count {
                let b = buf[i]
                if inString {
                    if escaped {
                        escaped = false
                    } else if b == UInt8(ascii: "\\") {
                        escaped = true
                    } else if b == UInt8(ascii: "\"") {
                        inString = false
                        if depth == 1 {
                            let content = String(decoding: buf[(stringStart + 1) ..< i], as: UTF8.self)
                            if keys.contains(content), found[content] == nil {
                                var j = i + 1
                                while j < buf.count, isWhitespace(buf[j]) { j += 1 }
                                if j < buf.count, buf[j] == UInt8(ascii: ":") {
                                    j += 1
                                    while j < buf.count, isWhitespace(buf[j]) { j += 1 }
                                    if j < buf.count, buf[j] == UInt8(ascii: "[") {
                                        found[content] = j
                                    }
                                }
                            }
                        }
                    }
                    i += 1
                    continue
                }
                switch b {
                case UInt8(ascii: "\""):
                    inString = true
                    stringStart = i
                case UInt8(ascii: "["), UInt8(ascii: "{"): depth += 1
                case UInt8(ascii: "]"), UInt8(ascii: "}"): depth -= 1
                default: break
                }
                i += 1
            }
        }
        if let idx = found["results"] { return ("results", idx) }
        if let idx = found["nodes"] { return ("nodes", idx) }
        if let idx = found["data"] { return ("data", idx) }
        return nil
    }

    /// True when a `decodeSnapshot` reason denotes a salvaged partial snapshot —
    /// the seam consumers use to flag understated counts without string-matching.
    static func isSalvageReason(_ reason: String) -> Bool { reason.hasPrefix("salvaged") }

    /// `decodeSnapshot` of a report's newest `ea-results` file, recording what it was: readable,
    /// cut off (its rows are a part of the fleet) or not rows at all.
    static func decodeNewest(_ data: Data) -> (rows: [EAResultRow]?, reason: String) {
        let decoded = decodeSnapshot(data)
        if let rows = decoded.rows {
            if isSalvageReason(decoded.reason) {
                BoundedFile.notePartialRead(kind: "ea-results", rows: rows.count)
            } else {
                AttentionLog.noteReadable(["ea-results"])
            }
        } else {
            BoundedFile.noteOtherRefusal(kind: "ea-results", reason: BoundedFile.notAListReason)
        }
        return decoded
    }

    /// First non-whitespace byte, or nil if the payload is empty/all-whitespace.
    private static func firstNonWhitespaceByte(_ data: Data) -> UInt8? {
        for b in data where b != 0x20 && b != 0x09 && b != 0x0A && b != 0x0D {
            return b
        }
        return nil
    }

    /// O(n), allocation-light byte scan (string/escape aware) returning the offset
    /// of the last `}` that closes a depth-1 top-level array element, or nil.
    /// Depth is always measured from the START of `data`, which must be (or begin
    /// at) an array's opening `[` — this is what lets `salvageTruncatedEnvelope`
    /// reuse this unmodified by handing it a slice re-based at the envelope
    /// array's `[`, rather than requiring a document-root offset.
    private static func lastDepth1ObjectEnd(_ data: Data) -> Int? {
        var depth = 0
        var inString = false
        var escaped = false
        var lastEnd: Int?
        data.withUnsafeBytes { (buf: UnsafeRawBufferPointer) in
            for i in 0 ..< buf.count {
                let b = buf[i]
                if inString {
                    if escaped { escaped = false }
                    else if b == UInt8(ascii: "\\") { escaped = true }
                    else if b == UInt8(ascii: "\"") { inString = false }
                    continue
                }
                switch b {
                case UInt8(ascii: "\""): inString = true
                case UInt8(ascii: "["), UInt8(ascii: "{"): depth += 1
                case UInt8(ascii: "]"), UInt8(ascii: "}"):
                    depth -= 1
                    if b == UInt8(ascii: "}") && depth == 1 { lastEnd = i }
                default: break
                }
            }
        }
        return lastEnd
    }

    /// PII-free description of an undecodable snapshot: array vs object, and the
    /// KEYS of the first element — never any values.
    private static func structuralSummary(_ data: Data) -> String {
        guard let json = try? JSONSerialization.jsonObject(with: data) else {
            return "not-json-or-empty"
        }
        if let arr = json as? [Any] {
            guard let first = arr.first else { return "empty-array" }
            if let obj = first as? [String: Any] {
                return "array-of-objects keys=[\(obj.keys.sorted().joined(separator: ","))]"
            }
            return "array-of-\(type(of: first))"
        }
        if let obj = json as? [String: Any] {
            return "object keys=[\(obj.keys.sorted().joined(separator: ","))]"
        }
        return "\(type(of: json))"
    }
}

// MARK: - Computer extension attributes list
// `jamf-cli pro computer-extension-attributes list --output json`

/// A single extension attribute definition returned by
/// `jamf-cli pro computer-extension-attributes list --output json`.
///
/// `dataType` values: "STRING" | "INTEGER" | "DATE" | "BOOLEAN"
/// `inputType` values: "TEXT" | "POPUP" | "SCRIPT"
struct ExtensionAttribute: Decodable, Sendable, Identifiable {
    let id: String?
    let name: String?
    /// Jamf data type: "STRING", "INTEGER", "DATE", "BOOLEAN".
    let dataType: String?
    let description: String?
    /// Input type: "TEXT", "POPUP", "SCRIPT".
    let inputType: String?
    let enabled: Bool?

    // jamf-cli emits camelCase for this endpoint.
    private enum CodingKeys: String, CodingKey {
        case id, name, dataType, description, inputType, enabled
    }

    /// Jamf's own name for `dataType` ("Integer", "String", "Date"), as the Jamf Pro console
    /// shows it.
    var dataTypeLabel: String { Self.dataTypeLabel(dataType) }

    /// The one label rule, shared with the workbook's EA Definitions sheet.
    static func dataTypeLabel(_ dataType: String?) -> String {
        guard let dataType, !dataType.isEmpty else { return "Unknown" }
        return dataType.capitalized
    }
}

// MARK: - Profile status
// `jamf-cli pro report profile-status --output json` returns a single-element
// envelope (verified against live output; same shape Python's
// `_write_profile_status` parses):
//   [{"summary": {"total_errors": N, "unique_profiles": N, "unique_devices": N,
//                 "days": N, "devices_high_failure": N, "devices_high_pending": N},
//     "failures": [{"device_type": "...", "name": "...", "id": "...", "errors": N,
//                   "devices": N, "last_error": "...", "top_error": "..."}],
//     "device_failures": [...], "device_pending": [...]}]

struct ProfileStatusEnvelope: Decodable, Sendable {
    let summary: ProfileFailureSummary?
    let failures: [ProfileFailureRow]?

    private enum CodingKeys: String, CodingKey { case summary, failures }
}

struct ProfileFailureSummary: Decodable, Sendable, Equatable {
    let totalErrors: Int?
    let uniqueProfiles: Int?
    let uniqueDevices: Int?
    let days: Int?

    private enum CodingKeys: String, CodingKey {
        case totalErrors = "total_errors"
        case uniqueProfiles = "unique_profiles"
        case uniqueDevices = "unique_devices"
        case days
    }
}

extension ProfileFailureSummary {
    /// Out-of-range counts read as nil (unreported); an extension keeps the memberwise init.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        totalErrors = try c.boundedCountIfPresent(forKey: .totalErrors)
        uniqueProfiles = try c.boundedCountIfPresent(forKey: .uniqueProfiles)
        uniqueDevices = try c.boundedCountIfPresent(forKey: .uniqueDevices)
        days = try c.boundedCountIfPresent(forKey: .days)
    }
}

/// Not Identifiable on purpose: identity is assigned once at load by
/// `PolicyHealthService` — a per-access computed id aborts SwiftUI Table (#185).
struct ProfileFailureRow: Decodable, Sendable {
    let deviceType: String?
    let name: String?
    let profileId: AnyCodable?
    let errors: AnyCodable?
    let devices: AnyCodable?
    let lastError: String?
    let topError: String?

    private enum CodingKeys: String, CodingKey {
        case deviceType = "device_type"
        case name
        case profileId = "id"
        case errors, devices
        case lastError = "last_error"
        case topError = "top_error"
    }
}

/// jamf-cli names a profile or app it could not resolve (a built-in item with a negative id)
/// by its id, so the row reads "-5" twice. Counted as the errors it carries, shown as unknown.
enum FailureRowName {
    static func display(name: String?, id: String?, noun: String) -> String {
        let trimmed = name?.trimmingCharacters(in: .whitespaces) ?? ""
        guard trimmed.isEmpty || trimmed == id else { return trimmed }
        return id.map { "Unknown \(noun) (ID \($0))" } ?? "Unknown \(noun)"
    }
}

// MARK: - Duplicate serials
// `jamf-cli pro report duplicate-serials --output json` (v1.23.0+)
// Shape (bare array, flat, pre-grouped by serial + ordered by numeric id):
// [ { "serial": String, "id": String, "name": String, "last_contact": String } ]
// Source: internal/commands/pro_report_serials.go — runReportDuplicateSerials
// returns `[]map[string]any` with exactly these four keys, and
// output.Formatter.printJSON does a plain `json.NewEncoder(w).Encode(data)` on
// that slice — no envelope, matching the classic-computer-groups convention.

/// Not Identifiable on purpose — a per-access computed id would abort SwiftUI
/// Table (#185). `id` is `AnyCodable` because jamf-cli has emitted record ids
/// as both JSON string and number across versions/commands — a strict
/// `String?` would invalidate the whole snapshot on one number-typed row.
struct DuplicateSerialRow: Decodable, Sendable {
    let serial: String?
    let id: AnyCodable?
    let name: String?
    let lastContact: String?

    private enum CodingKeys: String, CodingKey {
        case serial, id, name
        case lastContact = "last_contact"
    }
}

// MARK: - Advanced mobile device searches
// `jamf-cli pro advanced-mobile-device-searches list --output json`
// Shape: { "totalCount": N, "results": [ { "id": "211"(String), "name": String,
//   "criteria": [...], "displayFields": [String], "siteId": "-1"(String) } ] }

struct AdvancedMobileSearchCriterion: Decodable, Sendable, Equatable {
    let name: String?
    let priority: Int?
    let andOr: String?
    let searchType: String?
    let value: String?
    let openingParen: Bool?
    let closingParen: Bool?
}

struct AdvancedMobileSearchRow: Decodable, Sendable, Equatable {
    let id: String?
    let name: String?
    let criteria: [AdvancedMobileSearchCriterion]?
    let displayFields: [String]?
    let siteId: String?
}

// MARK: - Classic computer groups / classic mobile device groups
// `jamf-cli pro classic-computer-groups list --output json`
// `jamf-cli pro classic-mobile-device-groups list --output json`
// Shape (Classic API, snake_case, flat array): [ { "id": Int, "is_smart": Bool, "name": String } ]
// `is_smart` is optional in the wire shape; absent → treat as false (static group).

struct ClassicGroupRow: Decodable, Sendable, Equatable {
    let id: Int?
    let isSmart: Bool
    let name: String?

    private enum CodingKeys: String, CodingKey {
        case id
        case isSmart = "is_smart"
        case name
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(Int.self, forKey: .id)
        // Treat missing is_smart as false (static group) for forward-compat.
        isSmart = try container.decodeIfPresent(Bool.self, forKey: .isSmart) ?? false
        name = try container.decodeIfPresent(String.self, forKey: .name)
    }
}

// MARK: - Groups list (membership)
// `jamf-cli pro groups list --output json` (kind `groups`): a bare array, one row per Classic
// group with its member count. `groupJamfProId` is the Classic id as text, so it joins a
// `ClassicGroupRow` once the group type matches (a computer and a mobile group can share an id).
// Read field by field: a value of an unexpected type costs that field, never the row.

struct GroupsListRow: Decodable, Sendable, Equatable {
    let jamfProID: String?
    let name: String?
    let description: String?
    /// `COMPUTER` or `MOBILE`.
    let type: String?
    let membershipCount: Int?

    private enum CodingKeys: String, CodingKey {
        case jamfProID = "groupJamfProId"
        case name = "groupName"
        case description = "groupDescription"
        case type = "groupType"
        case membershipCount
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        jamfProID = c.lenientText(forKey: .jamfProID)
        name = c.lenientText(forKey: .name)
        description = c.lenientText(forKey: .description)
        type = c.lenientText(forKey: .type)
        membershipCount = c.lenientCount(forKey: .membershipCount)
    }
}

// MARK: - Mobile device inventory
// `jamf-cli pro mobile-devices list --section GENERAL --section HARDWARE --section SECURITY
// --section USER_AND_LOCATION --output json` (kind `mobile-devices-list`). A snapshot an older
// collect wrote as `mobile-device-inventory-details` has the same row shape.

struct MobileDeviceInventoryItem: Decodable, Sendable {
    let mobileDeviceId: String?
    let deviceType: String?
    let hardware: MobileDeviceHardware?
    let general: MobileDeviceGeneral?
    let userAndLocation: MobileDeviceUserLocation?
    let applications: [MobileDeviceApplication]?
    let security: MobileDeviceSecurity?

    private enum CodingKeys: String, CodingKey {
        case mobileDeviceId, deviceType, hardware, general, userAndLocation, applications, security
    }

    /// Explicit memberwise init with `hardware` defaulted, so demo/preview call
    /// sites that predate the `hardware` field keep compiling. `Decodable`
    /// synthesis is unaffected (no custom `init(from:)`).
    init(
        mobileDeviceId: String? = nil,
        deviceType: String? = nil,
        hardware: MobileDeviceHardware? = nil,
        general: MobileDeviceGeneral? = nil,
        userAndLocation: MobileDeviceUserLocation? = nil,
        applications: [MobileDeviceApplication]? = nil,
        security: MobileDeviceSecurity? = nil
    ) {
        self.mobileDeviceId = mobileDeviceId
        self.deviceType = deviceType
        self.hardware = hardware
        self.general = general
        self.userAndLocation = userAndLocation
        self.applications = applications
        self.security = security
    }
}

/// Hardware section of a mobile device. Only the form-factor fields and serial are decoded:
/// jamf-cli's `deviceType` is the OS family ("iOS"), so the iPad-vs-iPhone
/// distinction lives here in `model` ("iPhone 5 (CDMA)") / `modelIdentifier`
/// ("iPhone5,2"). Can arrive as `null` when the hardware section wasn't
/// requested/collected.
struct MobileDeviceHardware: Decodable, Sendable {
    let model: String?
    let modelIdentifier: String?
    /// `var` with a default keeps the memberwise initialiser source-compatible.
    var serialNumber: String? = nil
}

/// SECURITY section (collect requests it with `--section SECURITY`; a snapshot from an older
/// collect has none). The Jamf Pro API carries the posture flags here, with the jailbreak
/// flag spelled `jailBreakDetected`.
/// Earlier decoders read `passcodeCompliant`, `activationLockEnabled` and a jailbreak
/// status string under `general`, which `MobileFleetService` keeps as the fallback.
struct MobileDeviceSecurity: Decodable, Sendable {
    let activationLockEnabled: Bool?
    let passcodeCompliant: Bool?
    let dataProtected: Bool?
    let jailBreakDetected: Bool?
    /// False when no profile requires a passcode, though Jamf then still reports
    /// `passcodeCompliant: true`. `var` with a default keeps the memberwise init.
    var passcodePresent: Bool? = nil
}

struct MobileDeviceGeneral: Decodable, Sendable {
    let displayName: String?
    let serialNumber: String?
    let osVersion: String?
    let managed: Bool?
    let supervised: Bool?
    let lastInventoryUpdateDate: String?
    let deviceOwnershipType: String?
    let activationLockEnabled: Bool?
    let passcodeCompliant: Bool?
    let dataProtectionEnabled: Bool?
    let jailbreakDetected: String?
    let enrollmentMethodPrestage: MobileDevicePrestage?
    /// GENERAL's flag for a Shared iPad. `var` with a default keeps the memberwise
    /// initialiser source-compatible.
    var sharedIpad: Bool? = nil
    /// GENERAL's UDID, for the Security Cloud match (`externalId`).
    var udid: String? = nil
    /// GENERAL's site ID, matched to the `sites` snapshot for Group by.
    var siteId: String? = nil
}

extension MobileDeviceGeneral {
    private enum CodingKeys: String, CodingKey {
        case displayName, serialNumber, osVersion, managed, supervised, lastInventoryUpdateDate
        case deviceOwnershipType, activationLockEnabled, passcodeCompliant, dataProtectionEnabled
        case jailbreakDetected, enrollmentMethodPrestage, sharedIpad, udid, siteId
    }

    /// The synthesized decoding, plus `siteId` read leniently so a numeric ID does not fail the
    /// row. In an extension so the struct keeps its memberwise initialiser.
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            displayName: try values.decodeIfPresent(String.self, forKey: .displayName),
            serialNumber: try values.decodeIfPresent(String.self, forKey: .serialNumber),
            osVersion: try values.decodeIfPresent(String.self, forKey: .osVersion),
            managed: try values.decodeIfPresent(Bool.self, forKey: .managed),
            supervised: try values.decodeIfPresent(Bool.self, forKey: .supervised),
            lastInventoryUpdateDate: try values.decodeIfPresent(
                String.self, forKey: .lastInventoryUpdateDate),
            deviceOwnershipType: try values.decodeIfPresent(
                String.self, forKey: .deviceOwnershipType),
            activationLockEnabled: try values.decodeIfPresent(
                Bool.self, forKey: .activationLockEnabled),
            passcodeCompliant: try values.decodeIfPresent(Bool.self, forKey: .passcodeCompliant),
            dataProtectionEnabled: try values.decodeIfPresent(
                Bool.self, forKey: .dataProtectionEnabled),
            jailbreakDetected: try values.decodeIfPresent(String.self, forKey: .jailbreakDetected),
            enrollmentMethodPrestage: try values.decodeIfPresent(
                MobileDevicePrestage.self, forKey: .enrollmentMethodPrestage),
            sharedIpad: try values.decodeIfPresent(Bool.self, forKey: .sharedIpad),
            udid: try values.decodeIfPresent(String.self, forKey: .udid),
            siteId: values.lenientText(forKey: .siteId))
    }
}

/// ADE prestage detail attached to mobile devices enrolled via Automated Device
/// Enrollment. Decoded as `null` when the device wasn't ADE-enrolled.
struct MobileDevicePrestage: Decodable, Sendable {
    let mobileDevicePrestageId: String?
    let profileName: String?
}

/// Single application entry from the APPLICATIONS section, which collect does not request
/// (a snapshot from an older collect or a hand-run command may carry it). Only the fields
/// the UI surfaces (count + display name) are decoded; the upstream schema carries more
/// (version, managementStatus, size) but they're not needed yet.
struct MobileDeviceApplication: Decodable, Sendable {
    let identifier: String?
    let name: String?
}

struct MobileDeviceUserLocation: Decodable, Sendable {
    let username: String?
    let emailAddress: String?
    let department: String?
    let building: String?
}

// MARK: - Mobile device list (simple)
// `jamf-cli pro mobile-devices list --output json`

struct MobileDeviceListRow: Decodable, Sendable {
    let id: String?
    let name: String?
    let model: String?
    let serialNumber: String?
    let username: String?
    let type: String?
    /// Current jamf-cli list shape mirrors the inventory shape: form factor
    /// lives in `hardware.model` and the OS family in `deviceType`. Decoded
    /// additively so both the older flat shape (top-level `model`/`type`) and
    /// the current nested shape classify. Optional — nil for the older shape.
    let hardware: MobileDeviceHardware?
    let deviceType: String?
}

// MARK: - Classic iOS/mobile config profiles
// `jamf-cli pro classic-mobile-config-profiles list --output json`

struct MobileConfigProfileRow: Decodable, Sendable {
    let id: AnyCodable?
    let name: String?
    let category: String?
    let site: String?
    let description: String?
}

// MARK: - Protect overview
// `jamf-cli protect overview --output json`

struct ProtectOverviewItem: Decodable, Sendable {
    let value: AnyCodable?
    let extraFields: [String: AnyCodable]

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: DynamicCodingKey.self)
        var fields: [String: AnyCodable] = [:]
        for key in container.allKeys {
            fields[key.stringValue] = try container.decodeIfPresent(AnyCodable.self, forKey: key)
        }
        value = fields["value"]
        extraFields = fields
    }
}

private struct DynamicCodingKey: CodingKey {
    var stringValue: String
    var intValue: Int?
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { self.intValue = intValue; self.stringValue = "\(intValue)" }
}

// MARK: - Protect alert
// `jamf-cli protect alerts list --output json`: flattenAlert rows, `computer` is the host name.
// Protect rows decode field by field with `try?`, so a value of an unexpected type costs that
// field instead of emptying the whole list.

struct ProtectAlertRow: Decodable, Sendable {
    let uuid: String?
    let created: String?
    let severity: String?
    let status: String?
    let eventType: String?
    let hostName: String?
    /// The fired analytics' names, comma-joined as Protect writes them: the alert's rule.
    let analytics: String?

    private enum CodingKeys: String, CodingKey {
        case uuid, created, severity, status, eventType, computer, analytics
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        uuid = try? c.decodeIfPresent(String.self, forKey: .uuid)
        created = try? c.decodeIfPresent(String.self, forKey: .created)
        severity = try? c.decodeIfPresent(String.self, forKey: .severity)
        status = try? c.decodeIfPresent(String.self, forKey: .status)
        eventType = try? c.decodeIfPresent(String.self, forKey: .eventType)
        hostName = try? c.decodeIfPresent(String.self, forKey: .computer)
        analytics = try? c.decodeIfPresent(String.self, forKey: .analytics)
    }

    var isOpen: Bool { Self.isOpen(status: status) }

    /// Only Resolved and AutoResolved are closed; a missing status counts as open. AutoResolved can
    /// reopen to InProgress, so callers read the status from each snapshot and never cache it.
    static func isOpen(status: String?) -> Bool {
        let s = (status ?? "").trimmingCharacters(in: .whitespaces).lowercased()
        return s != "resolved" && s != "autoresolved"
    }
}

// MARK: - Protect computer
// `jamf-cli protect computers list --output json`: flattenComputer rows, unset fields omitted.

struct ProtectComputerRow: Decodable, Sendable {
    let uuid: String?
    let hostName: String?
    let serial: String?
    let modelName: String?
    let osString: String?
    let planName: String?
    let version: String?
    let webProtectionActive: Bool?
    /// Protect's full disk access status: Authorized is true, Unauthorized false, Unknown nil.
    let fullDiskAccess: Bool?
    let connectionStatus: String?
    let lastConnection: String?
    /// The threat-signature set the agent holds; a whole number in practice.
    let signaturesVersion: Double?
    /// Why the agent last dropped its connection, as Protect words it (`MQTT_KEEP_ALIVE_TIMEOUT`).
    let lastDisconnectionReason: String?
    /// When it last dropped it, as Protect writes it; `ProtectAgentHealth` parses it.
    let lastDisconnection: String?

    private enum CodingKeys: String, CodingKey {
        case signaturesVersion, lastDisconnectionReason, lastDisconnection
        case uuid, hostname, serial, modelName, osString, plan, version
        case osMajor, osMinor, osPatch
        case webProtectionActive, fullDiskAccess, connectionStatus, lastConnection
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        uuid = try? c.decodeIfPresent(String.self, forKey: .uuid)
        hostName = try? c.decodeIfPresent(String.self, forKey: .hostname)
        serial = try? c.decodeIfPresent(String.self, forKey: .serial)
        modelName = try? c.decodeIfPresent(String.self, forKey: .modelName)
        osString = ProtectComputerRow.osText(
            major: try? c.decodeIfPresent(Int.self, forKey: .osMajor),
            minor: try? c.decodeIfPresent(Int.self, forKey: .osMinor),
            patch: try? c.decodeIfPresent(Int.self, forKey: .osPatch),
            fallback: try? c.decodeIfPresent(String.self, forKey: .osString))
        planName = try? c.decodeIfPresent(String.self, forKey: .plan)
        version = try? c.decodeIfPresent(String.self, forKey: .version)
        webProtectionActive = try? c.decodeIfPresent(Bool.self, forKey: .webProtectionActive)
        let access = try? c.decodeIfPresent(String.self, forKey: .fullDiskAccess)
        fullDiskAccess = ProtectComputerRow.fullDiskAccessGranted(access)
        connectionStatus = try? c.decodeIfPresent(String.self, forKey: .connectionStatus)
        lastConnection = try? c.decodeIfPresent(String.self, forKey: .lastConnection)
        // JSON integers decode as Double, so one read takes either form.
        // A version outside whole-number range is not a version: not reported.
        signaturesVersion = (try? c.decodeIfPresent(Double.self, forKey: .signaturesVersion))
            .flatMap { wholeInt($0) == nil ? nil : $0 }
        lastDisconnectionReason = try? c.decodeIfPresent(
            String.self, forKey: .lastDisconnectionReason)
        lastDisconnection = try? c.decodeIfPresent(String.self, forKey: .lastDisconnection)
    }

    /// The signatures version as text: no ".0" on a whole number; nil when not reported.
    var signaturesVersionText: String? {
        signaturesVersion.flatMap {
            $0 == $0.rounded() ? wholeInt($0).map(String.init) : String($0)
        }
    }

    /// jamf-cli prints `osMajor`, `osMinor` and `osPatch` and no `osString`: "macOS 15.7.3",
    /// "macOS 15.7" for patch 0. A missing major falls back to `osString`, else nil.
    static func osText(major: Int?, minor: Int?, patch: Int?, fallback: String?) -> String? {
        guard let major else { return fallback }
        let tail = (patch ?? 0) == 0 ? "" : ".\(patch ?? 0)"
        return "macOS \(major).\(minor ?? 0)\(tail)"
    }

    /// Maps a FULL_DISK_ACCESS_STATUS value; the Protect Computers sheet uses it too.
    static func fullDiskAccessGranted(_ status: String?) -> Bool? {
        guard let status = status?.lowercased() else { return nil }
        switch status {
        case "authorized": return true
        case "unauthorized": return false
        default: return nil
        }
    }
}

/// A Jamf Protect plan from `protect plans list --output json` (flattenPlan rows).
/// `telemetry` is the assigned telemetry configuration's name, absent when none is assigned.
struct ProtectPlanRow: Sendable, Equatable {
    let name: String?
    let logLevel: String?
    let autoUpdate: Bool?
    let telemetry: String?
    /// Absent when the plan has none (jamf-cli leaves the key out).
    var usbControlSet: PlanReference = .absent
    /// `""` when the plan has none; absent on every row before jamf-cli 1.37.
    var preventListSets: PlanReference = .absent
}

/// A plan's reference to a set: absent, its names, or a value that is not text.
enum PlanReference: Sendable, Equatable {
    case absent, names(String), unreadable

    /// From a decoded JSON value: nil key is absent, a string is names, anything else unreadable.
    init(present: Bool, value: Any?) {
        guard present else { self = .absent; return }
        self = (value as? String).map(PlanReference.names) ?? .unreadable
    }
}

// Decoding sits in an extension so the memberwise initializer stays available to demo data.
extension ProtectPlanRow: Decodable {
    private enum CodingKeys: String, CodingKey {
        case name, logLevel, autoUpdate, telemetry, usbControlSet, preventListSets
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try? c.decodeIfPresent(String.self, forKey: .name)
        logLevel = try? c.decodeIfPresent(String.self, forKey: .logLevel)
        autoUpdate = try? c.decodeIfPresent(Bool.self, forKey: .autoUpdate)
        telemetry = try? c.decodeIfPresent(String.self, forKey: .telemetry)
        usbControlSet = Self.reference(c, .usbControlSet)
        preventListSets = Self.reference(c, .preventListSets)
    }

    private static func reference(
        _ c: KeyedDecodingContainer<CodingKeys>, _ key: CodingKeys
    ) -> PlanReference {
        guard c.contains(key) else { return .absent }
        return (try? c.decode(String.self, forKey: key)).map(PlanReference.names) ?? .unreadable
    }
}

// MARK: - AnyCodable
// Lightweight type-erased Codable for fields whose JSON type varies across
// jamf-cli versions or commands (Int / String / Bool / null coalesce at decode time).

struct AnyCodable: Codable, Sendable, CustomStringConvertible {
    let value: (any Sendable)?

    var description: String { stringValue }

    var stringValue: String {
        switch value {
        case let s as String: return s
        case let n as Int: return "\(n)"
        case let d as Double: return "\(d)"
        case let b as Bool: return b ? "true" : "false"
        default: return ""
        }
    }

    var intValue: Int? {
        switch value {
        case let n as Int: return n
        case let d as Double:
            // `Int(_:)` traps outside Int64 range; this returns nil instead.
            // `.towardZero` keeps the old truncating semantics (2.7 -> 2).
            return Int(exactly: d.rounded(.towardZero))
        case let s as String:
            if let i = Int(s) { return i }
            // Audit EAs sometimes print counts float-formatted ("3.0"). Accept
            // a whole-number Double string; a fractional one ("3.9") stays nil
            // rather than silently truncating to a different count.
            if let d = Double(s), d.truncatingRemainder(dividingBy: 1) == 0,
               d >= -2_147_483_648, d <= 2_147_483_647 {
                return Int(d)
            }
            return nil
        default: return nil
        }
    }

    var boolValue: Bool? {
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

    init(_ value: (any Sendable)?) {
        self.value = value
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            value = nil
        } else if let b = try? container.decode(Bool.self) {
            value = b
        } else if let i = try? container.decode(Int.self) {
            value = i
        } else if let d = try? container.decode(Double.self) {
            value = d
        } else if let s = try? container.decode(String.self) {
            value = s
        } else {
            value = nil
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch value {
        case let b as Bool: try container.encode(b)
        case let n as Int: try container.encode(n)
        case let d as Double: try container.encode(d)
        case let s as String: try container.encode(s)
        default: try container.encodeNil()
        }
    }
}

// MARK: - Lenient rows
// For report rows read field by field: a value of an unexpected type costs that field, and an
// element that is not an object costs that row, never the whole list.

extension KeyedDecodingContainer {
    /// The value as text whatever its JSON type (`90` reads as "90"); nil when absent, null or
    /// not a scalar.
    func lenientText(forKey key: Key) -> String? {
        guard let value = try? decodeIfPresent(AnyCodable.self, forKey: key),
              value.value != nil else { return nil }
        return value.stringValue
    }

    /// A count: a whole number from 0 to `Int32.max`, also from text ("3"). Anything else is
    /// nil, so a negative, fractional or huge value reads as unknown instead of a false figure
    /// or an overflow when counts are summed.
    func lenientCount(forKey key: Key) -> Int? {
        guard let value = try? decodeIfPresent(AnyCodable.self, forKey: key) else { return nil }
        if let number = value.value as? Double, number.rounded(.towardZero) != number {
            return nil
        }
        guard let count = value.intValue, (0...Int(Int32.max)).contains(count) else { return nil }
        return count
    }
}

extension KeyedDecodingContainer {
    /// A count a snapshot carries: 0...`SummaryJSONParser.maxSummaryNumber`, else a
    /// `DecodingError`, so a planted value refuses the document instead of reaching a sum.
    func boundedCount(forKey key: Key) throws -> Int {
        let count = try decode(Int.self, forKey: key)
        guard (0...SummaryJSONParser.maxSummaryNumber).contains(count) else {
            throw DecodingError.dataCorruptedError(
                forKey: key, in: self, debugDescription: "count is outside the allowed range")
        }
        return count
    }

    /// The optional twin: absent, null or out of range reads as nil (unreported, never 0).
    func boundedCountIfPresent(forKey key: Key) throws -> Int? {
        guard let count = try decodeIfPresent(Int.self, forKey: key),
              (0...SummaryJSONParser.maxSummaryNumber).contains(count) else { return nil }
        return count
    }
}

/// A list element that does not decode is nil instead of failing the list.
struct LenientElement<Row: Decodable>: Decodable {
    let row: Row?

    init(from decoder: Decoder) throws {
        row = try? Row(from: decoder)
    }

    /// The rows of a JSON array, bare or in its envelope, or nil when the data is neither.
    /// `skipped` counts the elements that were not rows.
    static func rows(in data: Data) -> (rows: [Row], skipped: Int)? {
        guard let elements = try? JSONDecoder().decode(
            [LenientElement<Row>].self, from: data.unwrappingResults)
        else { return nil }
        let rows = elements.compactMap(\.row)
        return (rows, elements.count - rows.count)
    }

    /// The rows of the snapshot at `url`, logging a file that is not a list and any element
    /// skipped; nil when the file cannot be read or is not a list. `nullIsEmpty` reads a file
    /// holding `null` as no rows: true for a list jamf-cli wrote, false for one the app wrote.
    static func rows(at url: URL, logging category: AppLogger.Category, nullIsEmpty: Bool) -> [Row]? {
        let name = ConfigSchema.displayText(url.lastPathComponent)
        guard let data = BoundedFile.readSnapshotLogged(url, category: category) else { return nil }
        guard let result = rows(in: nullIsEmpty ? data.nullAsEmptyList : data) else {
            AppLogger.event(category, .error, "\(name) is not a JSON list of rows; nothing read")
            return nil
        }
        if result.skipped > 0 {
            AppLogger.event(category, .notice,
                            "\(name): skipped \(result.skipped) entries that are not rows")
        }
        return result.rows
    }
}
