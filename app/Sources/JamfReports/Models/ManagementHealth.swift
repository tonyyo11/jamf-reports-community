import Foundation

/// What the `computers` snapshot, and the per-Mac section snapshots (`MacSectionFacts`), say
/// about how each managed Mac is managed: one calculation
/// every surface reads. Each figure is "the Macs that match, of the Macs that reported the
/// field"; a finding no Mac can be judged on has no figure, never 0 of 0.
///
/// Unmanaged and binary-missing Macs are in no finding: Jamf reports nulls for them and they
/// are listed elsewhere.
struct ManagementHealth: Sendable {
    enum Kind: Sendable { case gap, warning, neutral }

    /// The matching Macs and how many reported the field.
    struct Figure: Sendable {
        let records: [DeviceInventoryRecord]
        let evaluated: Int
        var count: Int { records.count }
    }

    /// Stable identities; Jamf status strings are data and are never part of a title.
    enum Finding: String, CaseIterable, Codable, Sendable {
        case profileExpired
        /// The three expiring buckets are disjoint.
        case profileExpiringCheckingIn
        case profileExpiringStale
        case profileExpiringCheckInUnknown
        case binaryBehind
        case notUserApproved
        case notMDMCapable
        case notSupervised
        case notEnrolledViaADE
        case attested
        case attestationPending
        case attestationProblem
        case batteryNeedsService
        case batteryLowCapacity
        /// From `MacSectionFacts`; the two certificate buckets are disjoint, expired first.
        case identityCertExpired
        case identityCertExpiring
        case multipleLocalAdmins
        case adminWithoutFileVault
        /// Disjoint: at or past the warning level and under critical, or at or past critical.
        case bootVolumeWarning
        case bootVolumeCritical

        var kind: Kind {
            switch self {
            case .profileExpired, .notUserApproved, .notMDMCapable, .identityCertExpired,
                 .bootVolumeCritical: .gap
            case .profileExpiringCheckingIn, .profileExpiringCheckInUnknown,
                 .attestationProblem, .identityCertExpiring, .adminWithoutFileVault,
                 .bootVolumeWarning: .warning
            // Already on the stale list, and it cannot renew until it checks in: a count here,
            // not a second place to chase the same Mac.
            case .profileExpiringStale: .neutral
            case .binaryBehind, .notSupervised, .notEnrolledViaADE, .attested,
                 .attestationPending, .batteryNeedsService, .batteryLowCapacity,
                 .multipleLocalAdmins: .neutral
            }
        }

        var title: String {
            switch self {
            case .profileExpired: L("MDM profile expired")
            case .profileExpiringCheckingIn: L("MDM profile expiring, still checking in")
            case .profileExpiringStale: L("MDM profile expiring, also stale")
            case .profileExpiringCheckInUnknown: L("MDM profile expiring, check-in unknown")
            case .binaryBehind: L("Jamf binary behind the newest in this fleet")
            case .notUserApproved: L("MDM not user-approved")
            case .notMDMCapable: L("Not MDM capable")
            case .notSupervised: L("Not supervised")
            case .notEnrolledViaADE: L("Not enrolled through Automated Device Enrollment")
            case .attested: L("Attested")
            case .attestationPending: L("Attestation pending")
            case .attestationProblem: L("Attestation problem")
            case .batteryNeedsService: L("Battery needs service")
            case .batteryLowCapacity: L("Battery capacity under 80%")
            case .identityCertExpired: L("Identity certificate expired")
            case .identityCertExpiring: L("Identity certificate expiring")
            case .multipleLocalAdmins: L("More than one local admin")
            case .adminWithoutFileVault: L("Admin without FileVault access")
            case .bootVolumeWarning: L("Boot volume at warning")
            case .bootVolumeCritical: L("Boot volume at critical")
            }
        }
    }

    /// Fields shown as a count per value, as Jamf gives the value.
    enum Breakdown: Sendable {
        case attestationProblem, batteryHealth, externalBootLevel, appleEnrollmentType
    }

    /// Fields shown as neutral on / off counts; never a gap.
    enum Toggle: Sendable, CaseIterable {
        case recoveryLock, activationLock, autoLoginDisabled, remoteDesktop, lockdownMode,
             awaitingConfiguration
    }

    struct OnOff: Sendable {
        let on: [DeviceInventoryRecord]
        let off: [DeviceInventoryRecord]
        var evaluated: Int { on.count + off.count }
    }

    static let defaultWarningDays = 90

    /// `thresholds.warning_disk_percent` and `critical_disk_percent`, which also set the disk
    /// EA bands; `defaults` is config.yaml's, for a workspace with no thresholds block.
    struct DiskLevels: Sendable, Equatable {
        var warning: Int
        var critical: Int
        static let defaults = DiskLevels(warning: 80, critical: 90)
    }
    static let batteryCapacityFloor = 80.0
    /// Battery states that are not a service need.
    private static let batteryOK: Set<String> = ["NORMAL", "UNSUPPORTED", "UNKNOWN"]

    /// Findings with a figure; a finding no Mac was judged on is absent.
    let figures: [Finding: Figure]
    let toggles: [Toggle: OnOff]
    /// Managed Macs judged at all; a toggle's "not reported" is this less its evaluated count.
    let managedCount: Int
    /// What "Jamf binary behind" compared each Mac with; nil when it has no figure.
    let binaryBaseline: BinaryBaseline?
    /// The section facts the certificate, admin and boot-volume findings were judged on, so a
    /// surface prints the value a Mac was judged by.
    let sections: MacSectionFacts
    /// The levels the boot-volume findings were judged at, so a printed figure can be kept apart
    /// from the level above it.
    let diskLevels: DiskLevels

    /// The server's version when it is known, else the newest any managed Mac reports.
    enum BinaryBaseline: Sendable, Hashable {
        case server(BinaryVersion)
        case fleet(BinaryVersion)

        var version: BinaryVersion {
            switch self { case .server(let v), .fleet(let v): v }
        }

        /// The finding's title, naming what it compared with: the card and the workbook both
        /// print this, so they cannot disagree.
        var title: String {
            switch self {
            case .server(let v): L("Jamf binary behind the server version (\(v.label))")
            case .fleet(let v): L("Jamf binary behind the newest binary in this fleet (\(v.label))")
            }
        }
    }
    private let breakdowns: [Breakdown: [String: [DeviceInventoryRecord]]]
    private let attentionIDs: Set<String>

    /// False when no managed Mac reported any management field. A calculator that judged nothing
    /// says nothing: its surfaces are left out, never written as "no gaps".
    var judgedAnything: Bool { !figures.isEmpty || !toggles.isEmpty || !breakdowns.isEmpty }

    /// A gap or warning finding was judged on at least one Mac, so "none has one" is a fact.
    var judgedGapsOrWarnings: Bool { figures.keys.contains { $0.kind != .neutral } }

    /// Macs per value for `breakdown`, sorted by value.
    func values(_ breakdown: Breakdown) -> [(value: String, records: [DeviceInventoryRecord])] {
        (breakdowns[breakdown] ?? [:]).sorted { $0.key < $1.key }
            .map { (value: $0.key, records: $0.value) }
    }

    /// The most values one breakdown shows. The values come from a snapshot a peer can write,
    /// so every surface shows this many at most, through `cappedValues`.
    static let maxShownValues = 5

    /// The `maxShownValues` most common values of `breakdown` (most Macs first, then by value),
    /// each as `ConfigSchema.displayText` shows it, and how many distinct values there are.
    func cappedValues(
        _ breakdown: Breakdown
    ) -> (shown: [(value: String, count: Int)], distinct: Int) {
        let all = (breakdowns[breakdown] ?? [:]).map { (value: $0.key, count: $0.value.count) }
            .sorted { ($1.count, $0.value) < ($0.count, $1.value) }
        let shown = all.prefix(Self.maxShownValues).map {
            (value: ConfigSchema.displayText($0.value), count: $0.count)
        }
        return (Array(shown), all.count)
    }

    /// The Mac is in a gap or warning finding; neutral findings never count.
    func needsAttention(_ record: DeviceInventoryRecord) -> Bool {
        attentionIDs.contains(record.id)
    }

    /// The population is the managed Macs with a Jamf binary. `ManagementSummary.definition` pins
    /// this filter, `addProfile`, `addFlags` and `addAttestation`: a change to what any of them
    /// counts bumps it, so Trends and alerts never compare two definitions.
    ///
    /// Expiry is judged at `now`, today on a screen; contact and staleness at `checkInsAsOf`, the
    /// snapshot's date, so a count and the Devices list it opens agree. Nil is `now`, for a
    /// report or summary made at the collect.
    init(
        records: [DeviceInventoryRecord], rule: StaleRule,
        warningDays: Int = ManagementHealth.defaultWarningDays, now: Date,
        checkInsAsOf: Date? = nil, serverVersion: BinaryVersion? = nil,
        sections: MacSectionFacts, diskLevels: DiskLevels
    ) {
        let managed = records.filter {
            !$0.isBinaryMissing && !BinaryMissing.isUnmanaged($0.managedState)
        }
        managedCount = managed.count
        var figures: [Finding: Figure] = [:]
        var breakdowns: [Breakdown: [String: [DeviceInventoryRecord]]] = [:]
        Self.addProfile(managed, rule, warningDays, (now, checkInsAsOf ?? now), &figures)
        binaryBaseline = Self.addBinary(managed, serverVersion, &figures)
        Self.addFlags(managed, &figures)
        Self.addAttestation(managed, &figures, &breakdowns)
        Self.addBattery(managed, &figures, &breakdowns)
        Self.addCertificates(managed, sections, warningDays, now, &figures)
        Self.addAccounts(managed, sections, &figures)
        Self.addBootVolume(managed, sections, diskLevels, &figures)
        self.sections = sections
        self.diskLevels = diskLevels
        func values(_ breakdown: Breakdown, _ field: (ManagementFacts) -> String?) {
            let reported = managed.filter { $0.management.flatMap(field) != nil }
            let grouped = Dictionary(grouping: reported) { $0.management.flatMap(field) ?? "" }
            if !grouped.isEmpty { breakdowns[breakdown] = grouped }
        }
        values(.externalBootLevel) { $0.externalBootLevel }
        values(.appleEnrollmentType) { $0.appleEnrollmentType }
        self.figures = figures
        self.breakdowns = breakdowns
        toggles = Self.toggles(managed)
        attentionIDs = Set(
            figures.filter { $0.key.kind != .neutral }.flatMap { $0.value.records.map(\.id) })
    }

    // MARK: - Findings

    /// Feeds `ManagementSummary`; a change to what counts here bumps its `definition`.
    private static func addProfile(
        _ managed: [DeviceInventoryRecord], _ rule: StaleRule, _ warningDays: Int,
        _ asOf: (expiry: Date, checkIns: Date), _ figures: inout [Finding: Figure]
    ) {
        let known = managed.compactMap { record in
            record.management?.mdmProfileExpiration.map { (record, $0) }
        }
        guard !known.isEmpty else { return }
        let horizon = asOf.expiry.addingTimeInterval(Double(warningDays) * 86_400)
        let expired = known.filter { $0.1 < asOf.expiry }.map(\.0)
        let expiring = known.filter { $0.1 >= asOf.expiry && $0.1 <= horizon }.map(\.0)
        func figure(_ list: [DeviceInventoryRecord]) -> Figure {
            Figure(records: list, evaluated: known.count)
        }
        figures[.profileExpired] = figure(expired)
        // A Mac with no known date is its own bucket, before the stale test: with no date,
        // the rule would fall back to a source flag that says nothing about its check-in.
        let unknown = expiring.filter { rule.age(of: $0.staleInputs, now: asOf.checkIns) == nil }
        let stale = expiring.filter {
            rule.age(of: $0.staleInputs, now: asOf.checkIns) != nil
                && $0.isStale(rule, now: asOf.checkIns)
        }
        let unknownIDs = Set(unknown.map(\.id)), staleIDs = Set(stale.map(\.id))
        figures[.profileExpiringCheckInUnknown] = figure(unknown)
        figures[.profileExpiringStale] = figure(stale)
        figures[.profileExpiringCheckingIn] = figure(
            expiring.filter { !unknownIDs.contains($0.id) && !staleIDs.contains($0.id) })
    }

    private static func addBinary(
        _ managed: [DeviceInventoryRecord], _ server: BinaryVersion?,
        _ figures: inout [Finding: Figure]
    ) -> BinaryBaseline? {
        let versions = managed.compactMap { record in
            record.management?.binaryVersion.map { (record, $0) }
        }
        let baseline: BinaryBaseline
        if let server, !versions.isEmpty {
            // The server is the fact, so one version across the fleet can still be behind it.
            baseline = .server(server)
        } else if Set(versions.map(\.1)).count >= 2, let newest = versions.map(\.1).max() {
            baseline = .fleet(newest)
        } else {
            return nil
        }
        figures[.binaryBehind] = Figure(
            records: versions.filter { $0.1 < baseline.version }.map(\.0),
            evaluated: versions.count)
        return baseline
    }

    /// The server's major.minor from the newest `jamf-pro-version` snapshot, at any age: Jamf
    /// Pro is not downgraded, so an old snapshot can only undercount until the next collect.
    /// Missing, unreadable or unparsable is nil, and the fleet comparison applies.
    static func serverVersion(dataDir: URL?) -> BinaryVersion? {
        guard let dataDir else { return nil }
        guard let file = FileManager.newestJSONFile(
            in: dataDir.appendingPathComponent(ReportEngine.jamfProVersionKind)) else {
            // A planted file is not none: asked so its refusal is recorded.
            _ = ServerHealth.newestIsPlanted(
                dataDir: dataDir, kind: ReportEngine.jamfProVersionKind)
            AttentionLog.noteNone([ReportEngine.jamfProVersionKind], in: dataDir)
            return nil
        }
        guard let data = BoundedFile.readNewestSnapshotLogged(
            file, kind: [ReportEngine.jamfProVersionKind], inside: dataDir)
        else { return nil }
        guard let text = ConnectionCheck.jamfProVersion(in: data),
              let version = BinaryVersion(text)
        else {
            BoundedFile.noteOtherRefusal(
                kind: ReportEngine.jamfProVersionKind,
                reason: BoundedFile.unexpectedShapeReason)
            return nil
        }
        AttentionLog.noteReadable([ReportEngine.jamfProVersionKind])
        return version
    }

    /// Feeds `ManagementSummary`; a change to what counts here bumps its `definition`.
    private static func addFlags(
        _ managed: [DeviceInventoryRecord], _ figures: inout [Finding: Figure]
    ) {
        let flags: [(Finding, KeyPath<ManagementFacts, Bool?>)] = [
            (.notUserApproved, \.userApprovedMDM), (.notMDMCapable, \.mdmCapable),
            (.notSupervised, \.supervised), (.notEnrolledViaADE, \.enrolledViaADE),
        ]
        for (finding, path) in flags {
            let reported = managed.filter { $0.management?[keyPath: path] != nil }
            guard !reported.isEmpty else { continue }
            figures[finding] = Figure(
                records: reported.filter { $0.management?[keyPath: path] == false },
                evaluated: reported.count)
        }
    }

    /// Feeds `ManagementSummary`; a change to what counts here bumps its `definition`.
    private static func addAttestation(
        _ managed: [DeviceInventoryRecord], _ figures: inout [Finding: Figure],
        _ breakdowns: inout [Breakdown: [String: [DeviceInventoryRecord]]]
    ) {
        // Hardware that cannot attest is out of the denominator, not a failure.
        let judged = managed.filter {
            guard let status = $0.management?.attestationStatus else { return false }
            return status != "MDA_UNSUPPORTED_DUE_TO_HARDWARE"
        }
        guard !judged.isEmpty else { return }
        func status(_ record: DeviceInventoryRecord) -> String? {
            record.management?.attestationStatus
        }
        let others = judged.filter { status($0) != "SUCCESS" && status($0) != "PENDING" }
        figures[.attested] = Figure(
            records: judged.filter { status($0) == "SUCCESS" }, evaluated: judged.count)
        figures[.attestationPending] = Figure(
            records: judged.filter { status($0) == "PENDING" }, evaluated: judged.count)
        figures[.attestationProblem] = Figure(records: others, evaluated: judged.count)
        breakdowns[.attestationProblem] = Dictionary(grouping: others) { status($0) ?? "" }
    }

    private static func addBattery(
        _ managed: [DeviceInventoryRecord], _ figures: inout [Finding: Figure],
        _ breakdowns: inout [Breakdown: [String: [DeviceInventoryRecord]]]
    ) {
        let health = managed.filter { $0.management?.batteryHealth != nil }
        if !health.isEmpty {
            let service = health.filter { !batteryOK.contains($0.management?.batteryHealth ?? "") }
            figures[.batteryNeedsService] = Figure(records: service, evaluated: health.count)
            breakdowns[.batteryHealth] = Dictionary(grouping: service) {
                $0.management?.batteryHealth ?? ""
            }
        }
        let capacity = managed.filter { $0.management?.batteryCapacityPercent != nil }
        if !capacity.isEmpty {
            figures[.batteryLowCapacity] = Figure(
                records: capacity.filter {
                    ($0.management?.batteryCapacityPercent ?? .infinity) < batteryCapacityFloor
                },
                evaluated: capacity.count)
        }
    }

    // MARK: - Section findings

    /// The Mac's identity certificates; nil when the certificates section did not report it.
    func identityCertificates(_ record: DeviceInventoryRecord) -> MacSectionFacts.Certificates? {
        record.numericJamfID.flatMap { sections.certificates[$0] }
    }

    func accounts(_ record: DeviceInventoryRecord) -> MacSectionFacts.Accounts? {
        record.numericJamfID.flatMap { sections.accounts[$0] }
    }

    func bootPercentUsed(_ record: DeviceInventoryRecord) -> Double? {
        record.numericJamfID.flatMap { sections.bootPercentUsed[$0] }
    }

    /// Expired when any identity certificate's expiry is past; else expiring when one falls in
    /// the warning window. A Mac with neither and an identity certificate it could not date is
    /// not evaluated: it cannot be called clear.
    private static func addCertificates(
        _ managed: [DeviceInventoryRecord], _ sections: MacSectionFacts, _ warningDays: Int,
        _ now: Date, _ figures: inout [Finding: Figure]
    ) {
        let horizon = now.addingTimeInterval(Double(warningDays) * 86_400)
        var expired: [DeviceInventoryRecord] = [], expiring: [DeviceInventoryRecord] = []
        var evaluated = 0
        for record in managed {
            guard let certs = record.numericJamfID.flatMap({ sections.certificates[$0] })
            else { continue }
            if certs.identityExpiries.contains(where: { $0 < now }) {
                expired.append(record)
            } else if certs.identityExpiries.contains(where: { $0 <= horizon }) {
                expiring.append(record)
            } else if certs.identityUnknown {
                continue
            }
            evaluated += 1
        }
        guard evaluated > 0 else { return }
        figures[.identityCertExpired] = Figure(records: expired, evaluated: evaluated)
        figures[.identityCertExpiring] = Figure(records: expiring, evaluated: evaluated)
    }

    private static func addAccounts(
        _ managed: [DeviceInventoryRecord], _ sections: MacSectionFacts,
        _ figures: inout [Finding: Figure]
    ) {
        let reported = managed.compactMap { record in
            record.numericJamfID.flatMap { sections.accounts[$0] }.map { (record, $0) }
        }
        let admins = reported.filter { $0.1.admins != nil }
        if !admins.isEmpty {
            figures[.multipleLocalAdmins] = Figure(
                records: admins.filter { $0.1.admins.map { $0 > 1 } == true }.map(\.0),
                evaluated: admins.count)
        }
        let fileVault = reported.filter { $0.1.adminsWithoutFileVault != nil }
        if !fileVault.isEmpty {
            figures[.adminWithoutFileVault] = Figure(
                records: fileVault.filter { $0.1.adminsWithoutFileVault.map { $0 > 0 } == true }
                    .map(\.0),
                evaluated: fileVault.count)
        }
    }

    /// Percent used against the configured levels, compared as numbers: 79.9 is under 80.
    private static func addBootVolume(
        _ managed: [DeviceInventoryRecord], _ sections: MacSectionFacts, _ levels: DiskLevels,
        _ figures: inout [Finding: Figure]
    ) {
        let reported = managed.compactMap { record in
            record.numericJamfID.flatMap { sections.bootPercentUsed[$0] }.map { (record, $0) }
        }
        guard !reported.isEmpty else { return }
        let warning = Double(levels.warning), critical = Double(levels.critical)
        figures[.bootVolumeCritical] = Figure(
            records: reported.filter { $0.1 >= critical }.map(\.0), evaluated: reported.count)
        figures[.bootVolumeWarning] = Figure(
            records: reported.filter { $0.1 >= warning && $0.1 < critical }.map(\.0),
            evaluated: reported.count)
    }

    private static func toggles(_ managed: [DeviceInventoryRecord]) -> [Toggle: OnOff] {
        let paths: [Toggle: KeyPath<ManagementFacts, Bool?>] = [
            .recoveryLock: \.recoveryLockEnabled, .activationLock: \.activationLockEnabled,
            .autoLoginDisabled: \.autoLoginDisabled, .remoteDesktop: \.remoteDesktopEnabled,
            .lockdownMode: \.lockdownModeEnabled, .awaitingConfiguration: \.awaitingConfiguration,
        ]
        var out: [Toggle: OnOff] = [:]
        for (toggle, path) in paths {
            let on = managed.filter { $0.management?[keyPath: path] == true }
            let off = managed.filter { $0.management?[keyPath: path] == false }
            if !on.isEmpty || !off.isEmpty { out[toggle] = OnOff(on: on, off: off) }
        }
        return out
    }
}
