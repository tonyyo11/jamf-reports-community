import Foundation

/// What the Audit screen's "Management health" card shows, built from `ManagementHealth` and
/// the enrollment token snapshot. Pure strings and tones, so the wording is testable and the
/// view only lays it out.
struct ManagementCard: Sendable, Equatable {
    enum Tone: Sendable, Equatable { case gap, warning, neutral }

    struct Row: Identifiable, Sendable, Equatable {
        let id: String
        let title: String
        let value: String
        let tone: Tone
        /// Jamf's own values, as given, one line.
        var breakdown: String?
        /// A gap or warning with Macs behind it opens those Macs in the device list.
        var opens: DeviceQuery?
    }

    var gaps: [Row] = []
    var warnings: [Row] = []
    var counts: [Row] = []
    var settings: [Row] = []
    var tokens: [Row] = []
    /// Why there are no token rows: "not collected" and "could not be read" read apart.
    var tokenNote: String?
    /// Said when the Computers snapshot could not be read: the card does not hide.
    var inventoryNote: String?
    /// The enrollment safety net; nil on a workspace with no Jamf Pro or that never collected
    /// the ADE device list.
    var safetyNet: EnrollmentSafetyNet?

    /// Draws nothing when there is nothing to say about management.
    var isEmpty: Bool {
        gaps.isEmpty && warnings.isEmpty && counts.isEmpty && settings.isEmpty
            && tokens.isEmpty && tokenNote == nil && inventoryNote == nil && safetyNet == nil
    }

    /// `health` is nil without a `computers` snapshot; a workspace with neither it nor a token
    /// snapshot gets no card.
    /// `inventoryUnreadable` is the inventory reader's own test for a snapshot that could not be
    /// read (`unreadableInventory`); it says so instead of hiding the card.
    static func build(
        health: ManagementHealth?, tokens snapshot: EnrollmentTokenSnapshot,
        inventoryUnreadable: Bool = false, safetyNet: EnrollmentSafetyNet? = nil
    ) -> ManagementCard? {
        var card = ManagementCard()
        if inventoryUnreadable {
            card.inventoryNote = L("Computers snapshot: could not be read")
        } else if let health, health.judgedAnything {
            card.addHealth(health)
        }
        card.addTokens(snapshot, hasHealth: !card.isEmpty)
        card.safetyNet = safetyNet
        return card.isEmpty ? nil : card
    }

    // MARK: - Findings

    private mutating func addHealth(_ health: ManagementHealth) {
        // Those findings are absent, which reads as "not collected"; the card says it is not so.
        let unreadable = health.sections.unreadableKinds
        if !unreadable.isEmpty {
            inventoryNote = L("Per-Mac snapshots could not be read, so these findings are not judged: \(Localization.joined(unreadable))")
        }
        for finding in ManagementHealth.Finding.allCases {
            guard let figure = health.figures[finding] else { continue }
            let row = Self.row(finding, figure, health)
            switch finding.kind {
            case .gap: gaps.append(row)
            case .warning: warnings.append(row)
            case .neutral: counts.append(row)
            }
        }
        for breakdown in [ManagementHealth.Breakdown.externalBootLevel, .appleEnrollmentType] {
            if let row = Self.valuesRow(breakdown, health) { counts.append(row) }
        }
        for toggle in ManagementHealth.Toggle.allCases {
            guard let onOff = health.toggles[toggle] else { continue }
            let notReported = max(health.managedCount - onOff.evaluated, 0)
            settings.append(Row(
                id: "toggle.\(toggle)", title: toggle.title,
                value: L(
                    "Macs: on \(onOff.on.count) · off \(onOff.off.count) · not reported \(notReported)"),
                tone: .neutral))
        }
    }

    private static func row(
        _ finding: ManagementHealth.Finding, _ figure: ManagementHealth.Figure,
        _ health: ManagementHealth
    ) -> Row {
        var title = finding.title
        if finding == .binaryBehind, let baseline = health.binaryBaseline {
            title = baseline.title
        }
        let marked = finding.kind != .neutral && figure.count > 0
        let tone: Tone = marked ? (finding.kind == .gap ? .gap : .warning) : .neutral
        var breakdown: String?
        switch finding {
        case .attestationProblem: breakdown = line(health.cappedValues(.attestationProblem))
        case .batteryNeedsService: breakdown = line(health.cappedValues(.batteryHealth))
        default: break
        }
        return Row(
            id: "finding.\(finding.rawValue)", title: title,
            value: L("\(figure.count) of \(figure.evaluated) Macs"), tone: tone,
            breakdown: breakdown, opens: marked ? DeviceQuery(
                platforms: [.macOS], predicates: [.reason(.management(finding))],
                shown: ShownFigure(count: figure.count, figure: .other),
                // Management health reads every Mac's record, scope or not.
                listsWholeFleet: true) : nil)
    }

    private static func valuesRow(
        _ breakdown: ManagementHealth.Breakdown, _ health: ManagementHealth
    ) -> Row? {
        let values = health.cappedValues(breakdown)
        guard values.distinct > 0 else { return nil }
        let total = health.values(breakdown).reduce(0) { $0 + $1.records.count }
        let title = breakdown == .externalBootLevel
            ? L("External boot level") : L("Enrollment type")
        let format = breakdown == .appleEnrollmentType
            ? ManagementDetail.enrollmentTypeValue : ManagementDetail.displayValue
        // The Macs with no value are named, as the settings rows do, so "Supervised 1" beside
        // "Not supervised: 0 of 5" does not read as a contradiction.
        let unreported = health.managedCount - total
        let detail = line(values, format: format).map {
            unreported > 0 ? $0 + " · " + L("not reported: \(unreported)") : $0
        }
        return Row(
            id: "values.\(breakdown)", title: title,
            value: L("\(total) of \(health.managedCount) Macs"), tone: .neutral,
            breakdown: detail)
    }

    /// "Value ×3 · Other ×1", the most common values in `ManagementDetail.displayValue` wording
    /// (or `format`'s), with "5 of 12 values" when there are more than are shown.
    private static func line(
        _ values: (shown: [(value: String, count: Int)], distinct: Int),
        format: (String) -> String = ManagementDetail.displayValue
    ) -> String? {
        guard values.distinct > 0 else { return nil }
        let text = values.shown
            .map { "\(format($0.value)) ×\($0.count)" }
            .joined(separator: " · ")
        return values.distinct > values.shown.count
            ? text + " · " + L("\(values.shown.count) of \(values.distinct) values") : text
    }

    // MARK: - Enrollment token

    private mutating func addTokens(_ snapshot: EnrollmentTokenSnapshot, hasHealth: Bool) {
        if snapshot.readFailed {
            tokenNote = L("Automated Device Enrollment token: could not be read")
        } else if !snapshot.isDetected {
            // Said only beside other management findings; alone it would be a card of nothing.
            if hasHealth { tokenNote = L("Automated Device Enrollment token: not collected") }
        } else {
            tokens = snapshot.tokens.enumerated().map { Self.tokenRow($1, position: $0) }
        }
    }

    static func tokenRow(_ token: EnrollmentToken, position: Int) -> Row {
        let title = token.name ?? L("Unnamed instance")
        let id = "token.\(position)"
        guard let days = token.daysLeft else {
            return Row(id: id, title: title, value: L("not reported"), tone: .neutral)
        }
        let tone: Tone = switch token.state {
        case .expired: .gap
        case .expiring: .warning
        case .ok, .notReported: .neutral
        }
        return Row(id: id, title: title, value: tokenWording(days: days), tone: tone)
    }

    static func tokenWording(days: Int) -> String {
        switch days {
        case ..<(-1): L("expired \(-days) days ago")
        case -1: L("expired 1 day ago")
        case 0: L("expires today")
        case 1: L("expires in 1 day")
        default: L("expires in \(days) days")
        }
    }

    /// The card for a workspace: the inventory's management health and the newest token
    /// snapshot. Runs off the main actor.
    /// No Mac and a warning from the reader that is not only advice: a snapshot that could not
    /// be read, not an empty fleet.
    nonisolated static func unreadableInventory(_ inventory: DeviceInventorySnapshot) -> Bool {
        inventory.devices.isEmpty
            && inventory.warnings.contains { !inventory.advisories.contains($0) }
    }

    /// `hasJamfPro`: the environment has Jamf Pro, the only product whose ADE list is read.
    nonisolated static func load(
        profile: String, inventory: DeviceInventorySnapshot, warningDays: Int,
        diskLevels: ManagementHealth.DiskLevels, hasJamfPro: Bool = false,
        maxCacheAgeHours: Int? = nil, now: Date = Date()
    ) -> ManagementCard? {
        // A data folder that cannot be resolved is a read failure, not "not collected".
        load(dataDir: try? WorkspacePaths.dataDir(for: profile), inventory: inventory,
             warningDays: warningDays, diskLevels: diskLevels, hasJamfPro: hasJamfPro,
             maxCacheAgeHours: maxCacheAgeHours, now: now)
    }

    /// `load(profile:...)` over an explicit data folder; nil is a folder that did not resolve.
    nonisolated static func load(
        dataDir: URL?, inventory: DeviceInventorySnapshot, warningDays: Int,
        diskLevels: ManagementHealth.DiskLevels, hasJamfPro: Bool = false,
        maxCacheAgeHours: Int? = nil, now: Date = Date()
    ) -> ManagementCard? {
        let health = inventory.devices.contains { $0.management != nil }
            ? ManagementHealth(
                // Counted from their dates: the loader counted check-in days at today.
                records: inventory.devices.map(FleetDeviceStore.judged),
                rule: StaleRule(days: inventory.staleDays, basis: inventory.staleBasis),
                warningDays: warningDays, now: now,
                // The newer of the two Mac files' days, never past now. An undated `computers`
                // file leaves now, not an older compliance day.
                checkInsAsOf: inventory.computersDate.map {
                    min(now, max($0, inventory.fileDates["device-compliance"] ?? $0))
                },
                serverVersion: ManagementHealth.serverVersion(dataDir: dataDir),
                sections: MacSectionFacts.load(dataDir: dataDir, now: now),
                diskLevels: diskLevels)
            : nil
        let tokens = dataDir.map {
            EnrollmentTokenSnapshot.load(dataDir: $0, warningDays: warningDays, now: now)
        } ?? .unreadable
        // A `computers` file that could not be read leaves the Macs of a compliance report beside
        // it as the inventory, which carry no management data: say so, as for an empty inventory.
        let unreadable = unreadableInventory(inventory) || inventory.computersUnreadable != nil
        let safetyNet = hasJamfPro ? dataDir.flatMap {
            EnrollmentSafetyNet.load(
                dataDir: $0,
                inventory: unreadable
                    ? nil : .init(records: inventory.devices, day: inventory.computersDate),
                maxCacheAgeHours: maxCacheAgeHours,
                now: now)
        } : nil
        return build(
            health: health, tokens: tokens, inventoryUnreadable: unreadable, safetyNet: safetyNet)
    }
}

extension ManagementHealth.Toggle {
    var title: String {
        switch self {
        case .recoveryLock: L("Recovery Lock")
        case .activationLock: L("Activation Lock")
        case .autoLoginDisabled: L("Automatic login disabled")
        case .remoteDesktop: L("Remote Desktop")
        case .lockdownMode: L("Lockdown Mode")
        case .awaitingConfiguration: L("Awaiting configuration")
        }
    }
}
