import Foundation

/// A column of the device list and its export.
enum DeviceColumn: Hashable, Sendable {
    case name, platform, serial, os, lastContact, user, model, risk, reason
    /// The Security Cloud risk category, or the layer's state where the device has no row.
    case securityCloudRisk
    case fact(DeviceFact)
}

/// The column rule (spec section 4) and each cell's text, shared by the table and the export so
/// the two cannot disagree. Text goes through `L`; the export runs it inside
/// `Localization.english`.
enum DeviceColumns {
    /// Name, serial, OS and last contact always; platform unless the workspace has one; user,
    /// model, risk and each fact when a device of a listed platform has it; reason with Needs
    /// attention on.
    /// Decided over the workspace's devices on the listed platforms, not the matched rows. The
    /// export keeps all of them; the table draws `screenColumns`, which a fact filter reshapes.
    static func shown(devices: [FleetDevice], query: DeviceQuery) -> [DeviceColumn] {
        let listed = query.platforms.isEmpty
            ? devices : devices.filter { query.platforms.contains($0.platform) }
        var columns: [DeviceColumn] = [.name]
        if Set(devices.map(\.platform)).count > 1 { columns.append(.platform) }
        columns += [.serial, .os, .lastContact]
        if listed.contains(where: { $0.user != nil }) { columns.append(.user) }
        if listed.contains(where: { $0.model != nil }) { columns.append(.model) }
        if listed.contains(where: { $0.riskLevel != nil }) { columns.append(.risk) }
        // Keyed on the layer's entry, not a row: a withheld match still says why in the column.
        if listed.contains(where: { $0.layers[.securityCloud] != nil }) {
            columns.append(.securityCloudRisk)
        }
        // A fact not collected for any listed device is not drawn; the not-collected line names it.
        columns += DeviceFact.allCases.filter { fact in
            listed.contains { device in
                switch device.readings[fact] {
                case nil, .notCollected?: false
                default: true
                }
            }
        }.map(DeviceColumn.fact)
        if query.predicates.contains(.needsAttention) { columns.append(.reason) }
        return columns
    }

    /// The columns the on-screen table draws: `shown` less what the name cell's second line or
    /// the glyph already says (model, platform), then capped so the table fits the 640 pt page.
    /// A fact the query filters on comes first, then reason, last contact, OS, user, risk,
    /// Security Cloud risk, serial; the export keeps every `shown` column.
    static func screenColumns(_ shown: [DeviceColumn], query: DeviceQuery) -> [DeviceColumn] {
        let filtered = Set(query.predicates.compactMap { predicate -> DeviceFact? in
            if case .reading(let fact, _) = predicate { fact } else { nil }
        })
        let priority: [DeviceColumn] = filtered.sorted { $0.rawValue < $1.rawValue }
            .map(DeviceColumn.fact)
            + [.reason, .lastContact, .os, .user, .risk, .securityCloudRisk, .serial]
        let keep = Set(priority.filter(shown.contains).prefix(maxDataColumns))
        return shown.filter { $0 == .name || keep.contains($0) }
    }

    /// Columns after the name cell that fit 640 pt without a sideways scroll: a full set fits
    /// `PageTableMetrics.pageTableWidth` with `columnsWidth`'s spacing.
    static let maxDataColumns = 4

    /// A column's minimum and ideal width on screen among `columns`. Name takes all the others
    /// leave of `PageTableMetrics.pageTableWidth`, so the ideals of a full set add up to it and
    /// the rows reach the page edge in every language. `riskWidth` is `riskWidth()`,
    /// `serialWidth` is `serialWidth(_:)` over the listed devices.
    static func screenWidth(
        _ column: DeviceColumn, among columns: [DeviceColumn], riskWidth: CGFloat,
        serialWidth: CGFloat = 96
    ) -> (min: CGFloat, ideal: CGFloat) {
        switch column {
        case .name:
            let others = columns.filter { $0 != .name }
                .map {
                    screenWidth($0, among: columns, riskWidth: riskWidth, serialWidth: serialWidth)
                        .ideal
                }
            let left = PageTableMetrics.pageTableWidth - PageTableMetrics.columnsWidth(others + [0])
            // Capped at 170, a narrow Risk (Spanish, Japanese) left a strip past the last
            // column. Below 96 (a wide Risk under Differentiate Without Color) it scrolls.
            let ideal = max(96, left)
            return (min(120, ideal), ideal)
        case .os: return (48, 52)
        case .lastContact: return (84, 100)
        case .user: return (64, 80)
        case .risk: return (riskWidth, riskWidth)
        // Plain text that truncates, not a pill.
        case .securityCloudRisk: return (64, 72)
        case .reason: return (80, 90)
        case .fact: return (60, 72)
        case .serial: return (min(80, serialWidth), serialWidth)
        case .model, .platform: return (80, 96)
        }
    }

    /// The Serial column: the widest listed serial, never below 96. Name takes the width from
    /// what it leaves; at 96 a School serial ("MHSA004CB4B", 97 pt of text) truncated.
    static func serialWidth(_ devices: [FleetDevice]) -> CGFloat {
        max(96, PageTableMetrics.cellWidth(Set(devices.compactMap(\.serial))))
    }

    /// The Risk column: the widest level pill in the current language, and never narrower than
    /// its header title and the sort chevron beside it. English "Critical" needs about 72 pt; a
    /// longer translation of a level (French "Aucun problème" was 113) widens Risk and takes that
    /// width from Name.
    static func riskWidth(
        levels: [String] = DeviceRisk.Level.allCases.map(\.displayLabel),
        title: String = L("Risk"), differentiate: Bool = false
    ) -> CGFloat {
        PageTableMetrics.pillColumn(levels, title: title, glyph: differentiate, sortable: true)
    }

    /// The name cell's second line: the model, then Shared iPad, Supervised or, for a Mac, Mac.
    static func nameDetail(_ device: FleetDevice) -> String {
        let kind: String? = if device.readings[.sharedIPad] == .value(FleetDevice.on) {
            L("Shared iPad")
        } else if device.readings[.supervised] == .value(FleetDevice.on) {
            L("Supervised")
        } else if device.platform == .macOS {
            L("Mac")
        } else {
            nil
        }
        return [device.model, kind].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// The `DeviceSort.column` a table column sorts by.
    static func sortColumn(_ column: DeviceColumn) -> String {
        switch column {
        case .name: DeviceSort.name
        case .platform: DeviceSort.platform
        case .serial: DeviceSort.serial
        case .os: DeviceSort.os
        case .lastContact: DeviceSort.lastContact
        case .user: DeviceSort.user
        case .model: DeviceSort.model
        case .risk: DeviceSort.risk
        case .reason: DeviceSort.reason
        case .securityCloudRisk: DeviceSort.securityCloudRisk
        case .fact(let fact): fact.rawValue
        }
    }

    /// The risk score is the app's own, and Devices offers Jamf Security Cloud's beside it, so
    /// text with room for it says whose. The column heading has none: the longer title takes
    /// Name below the width that shows a Mac's name whole.
    static var sourcedRiskTitle: String { L("\(ProductName.display) risk") }

    static func title(_ column: DeviceColumn) -> String {
        switch column {
        case .name: L("Name")
        case .platform: L("Platform")
        case .serial: L("Serial")
        case .os: L("OS")
        case .lastContact: L("Last contact")
        case .user: L("User")
        case .model: L("Model")
        case .risk: L("Risk")
        case .reason: L("Reason")
        case .securityCloudRisk: L("Security Cloud risk")
        case .fact(let fact): fact.title
        }
    }

    /// The cell's text; "" for a fact the device's platform does not have. An export writes
    /// dates as `yyyy-MM-dd`, the same on every Mac. `fileVaultNoted` (from
    /// `FleetDeviceStore.fileVaultNoted`) adds the hardware-encrypted note to an Off FileVault.
    static func text(
        _ column: DeviceColumn, of device: FleetDevice, export: Bool = false,
        fileVaultNoted: Bool = false
    ) -> String {
        switch column {
        case .name: device.name ?? ""
        case .platform: device.platform.rawValue
        case .serial: device.serial ?? ""
        case .os: device.osVersion ?? ""
        case .user: device.user ?? ""
        case .model: device.model ?? ""
        case .lastContact:
            device.lastContact.map { lastContactText($0, export: export) }
                ?? ageText(device.staleAge)
        case .risk: riskText(device)
        case .reason:
            device.reasons.map { export ? $0.title : $0.screenTitle }.joined(separator: ", ")
        case .securityCloudRisk: securityCloudText(device)
        case .fact(.fileVault) where fileVaultNoted
            && device.readings[.fileVault] == .value(FleetDevice.off):
            SecurityControlPolicy.hardwareEncryptedFileVaultOffShortLabel
        case .fact(let fact): device.readings[fact].map(readingText) ?? ""
        }
    }

    /// The level and score, as the list's Risk badge shows them ("High · 72").
    static func riskText(_ device: FleetDevice) -> String {
        guard let level = device.riskLevel else { return "" }
        return device.riskScore.map { "\(level.displayLabel) · \($0)" } ?? level.displayLabel
    }

    /// The category as Jamf wrote it, trimmed; the layer's state in words for a device with no
    /// row; "" where the workspace has no Security Cloud layer for it.
    static func securityCloudText(_ device: FleetDevice) -> String {
        if let facts = device.securityCloud {
            let category = facts.riskCategory?.trimmingCharacters(in: .whitespaces) ?? ""
            return category.isEmpty ? L("Not reported") : category
        }
        return device.layers[.securityCloud].map(DeviceListText.layerWords) ?? ""
    }

    /// `inventoryNote` false leaves the "(inventory)" off, for a narrow cell that marks it instead.
    static func lastContactText(
        _ contact: LastContact, export: Bool = false, inventoryNote: Bool = true
    ) -> String {
        let date = export
            ? day(contact.date) : IssuesBlockText.day(contact.date, yearUnlessCurrent: true)
        return contact.kind == .inventory && inventoryNote ? L("\(date) (inventory)") : date
    }

    /// With no date: "Never" for a device the source says never checked in, its day count when
    /// the source gives only that ("Today" for 0, as the older screens say), "Unknown" when it
    /// gives nothing.
    static func ageText(_ age: StaleAge?) -> String {
        switch age {
        case .never?: L("Never")
        case .days(0)?: L("Today")
        case .days(let days)?: days == 1 ? L("\(days) day ago") : L("\(days) days ago")
        case nil: L("Unknown")
        }
    }

    /// `yyyy-MM-dd` in the Mac's time zone, for an export.
    static func day(_ date: Date) -> String {
        Date.ISO8601FormatStyle(timeZone: .current).year().month().day().format(date)
    }

    /// A group's name in words: a reason's title, or "Not set" for no value. A School device
    /// outside Automated Device Enrollment has no location, so that group says why.
    static func groupTitle(
        _ name: String, field: DeviceGroupField?, screen: Bool = false
    ) -> String {
        if name.isEmpty {
            return field == .location
                ? L("Not set: not in Automated Device Enrollment or no location") : L("Not set")
        }
        if field == .reason { return AttentionReason.title(forKey: name, screen: screen) ?? name }
        return name
    }

    /// Absent is never off or zero: not reported and not collected say so.
    static func readingText(_ reading: Reading<String>) -> String {
        switch reading {
        case .value(FleetDevice.on): L("On")
        case .value(FleetDevice.off): L("Off")
        case .value(let value): value
        case .notReported: L("Not reported")
        case .notCollected: L("Not collected")
        }
    }
}

extension DeviceFact {
    var title: String {
        switch self {
        case .managed: L("Managed")
        case .supervised: L("Supervised")
        case .fileVault: L("FileVault")
        case .sip: L("SIP")
        case .firewall: L("Firewall")
        case .gatekeeper: L("Gatekeeper")
        case .bootstrapToken: L("Bootstrap token")
        case .patchFailures: L("Patch failures")
        case .passcode: L("Passcode")
        case .dataProtection: L("Data protection")
        case .activationLock: L("Activation Lock")
        case .jailbreak: L("Jailbroken")
        case .sharedIPad: L("Shared iPad")
        case .enrolType: L("Enrollment type")
        case .battery: L("Battery")
        case .capacity: L("Storage")
        case .protectConnection: L("Jamf Protect connection")
        case .protectSignatures: L("Jamf Protect signatures")
        case .protectAgent: L("Jamf Protect agent")
        }
    }
}

extension AttentionReason {
    /// The reason in words, for the Reason cell, a group header and the export.
    var title: String {
        switch self {
        case .jailbroken: L("Jailbroken")
        case .noJamfBinary: L("No Jamf binary")
        case .agentDisconnected: L("Agent disconnected")
        case .highRisk: L("High risk")
        case .management(let finding): finding.title
        case .unmanaged: L("Unmanaged")
        case .passcode: L("No passcode")
        case .dataProtection: L("Data protection off")
        case .neverInventoried: L("Never inventoried")
        case .contactGap: L("Contact gap")
        case .stale: L("Stale")
        case .signaturesBehind: L("Signatures behind")
        case .agentBehindInstaller: L("Agent behind installer")
        case .osBehind: L("OS behind")
        case .updateErrors: L("Update errors")
        }
    }

    /// The reason as a screen shows it. `title` stays the export's wording; `highRisk` covers
    /// Critical too, which only the screen says.
    var screenTitle: String {
        if case .highRisk = self { return L("High or critical risk") }
        return title
    }

    /// The group name for a `DeviceGroupField.reason` key, in words; nil for an unknown key.
    static func title(forKey key: String, screen: Bool = false) -> String? {
        allInOrder.first { $0.key == key }.map { screen ? $0.screenTitle : $0.title }
    }
}
