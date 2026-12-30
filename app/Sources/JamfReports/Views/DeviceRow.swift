import SwiftUI

/// One cell of a device row, for any platform: the list's `Table` columns and any stack that
/// lists devices draw this, so every list shows a device the same way. The text is
/// `DeviceColumns.text`; the colour and the spoken value are the static functions below.
struct DeviceCell: View {
    let column: DeviceColumn
    let device: FleetDevice
    let staleRule: StaleRule
    var fileVaultNoted = false

    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        switch column {
        case .name: nameCell
        case .lastContact: lastContact
        case .risk: risk
        case .fact(let fact) where device.readings[fact] == nil:
            Text(verbatim: "")
                .accessibilityLabel(L("Does not apply to this platform"))
        default:
            let shown = Self.shownText(column, of: device, fileVaultNoted: fileVaultNoted)
            let reason = Self.notCollectedHelp(column, device)
            Text(shown)
                .lineLimit(1)
                .foregroundStyle(column == .name ? Theme.Colors.fg : Theme.Text.secondary)
                .tableCellText(shown, whole: reason.isEmpty ? nil : reason)
        }
    }

    private var nameCell: some View {
        HStack(spacing: 8) {
            DevicePlatformGlyph(platform: device.platform)
            VStack(alignment: .leading, spacing: 1) {
                let name = DeviceColumns.text(.name, of: device, fileVaultNoted: fileVaultNoted)
                Text(name)
                    .lineLimit(1)
                    .foregroundStyle(Theme.Colors.fg)
                    .tableCellText(name)
                let detail = DeviceColumns.nameDetail(device)
                if !detail.isEmpty {
                    Text(detail)
                        .font(.footnote)
                        .lineLimit(1)
                        .foregroundStyle(Theme.Text.secondary)
                        .tableCellText(detail)
                }
            }
        }
        .padding(.vertical, 2)
        .frame(minHeight: PageTableMetrics.deviceNameMinHeight, alignment: .leading)
    }

    /// The cell's text; a plain text column with no value reads "—", as the other tables' empty
    /// cells do. A blank cell cannot be told from one that did not load. The export keeps
    /// `DeviceColumns.text`, which writes an empty field.
    static func shownText(
        _ column: DeviceColumn, of device: FleetDevice, fileVaultNoted: Bool = false
    ) -> String {
        let text = DeviceColumns.text(column, of: device, fileVaultNoted: fileVaultNoted)
        switch column {
        case .serial, .os, .user, .model: return text.isEmpty ? "—" : text
        default: return text
        }
    }

    /// Why a "Not collected" cell has no value; empty for any other cell.
    static func notCollectedHelp(_ column: DeviceColumn, _ device: FleetDevice) -> String {
        guard case .fact(let fact) = column, case .notCollected(let reason)? = device.readings[fact]
        else { return "" }
        return L("Not collected: \(DeviceListText.reasonText(reason))")
    }

    private var lastContact: some View {
        let tone = Self.contactTone(device, rule: staleRule)
        return HStack(spacing: 4) {
            if tone != .normal {
                Image(systemName: "clock.badge.exclamationmark")
                    .font(Theme.Fonts.caption.weight(.semibold))
                    .foregroundStyle(Self.color(tone, contrast: contrast))
                    .accessibilityHidden(true)
            }
            // Two lines fit the row (it is as tall as a two-line name), so "52 days ago" and a
            // longer translated age wrap instead of truncating.
            Mono(text: shownContactText, color: Self.color(tone, contrast: contrast))
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            if fromInventory {
                // The "(inventory)" note does not fit a 640 pt table; the help and the spoken
                // value carry it.
                Text(verbatim: "·").foregroundStyle(Theme.Text.secondary).accessibilityHidden(true)
            }
        }
        .help(fromInventory ? DeviceColumns.text(.lastContact, of: device) : "")
        .accessibilityElement(children: .ignore)
        .accessibilityValue(Self.contactAccessibilityValue(device, rule: staleRule))
    }

    @ViewBuilder private var risk: some View {
        if let level = device.riskLevel {
            Pill(text: Self.riskPillText(level), tone: Self.riskTone(for: level))
                .help(Self.riskHelp(device))
        }
    }

    // MARK: - Last contact

    private var fromInventory: Bool { device.lastContact?.kind == .inventory }

    private var shownContactText: String {
        guard let contact = device.lastContact, fromInventory else {
            return DeviceColumns.text(.lastContact, of: device)
        }
        return DeviceColumns.lastContactText(contact, inventoryNote: false)
    }

    enum ContactTone: Equatable { case normal, warn, danger }

    /// Warn when the device is stale, danger at six times the stale days (the oldest band).
    static func contactTone(_ device: FleetDevice, rule: StaleRule) -> ContactTone {
        guard device.reasons.contains(.stale) else { return .normal }
        return rule.band(for: device.staleAge) == .oldest ? .danger : .warn
    }

    static func color(_ tone: ContactTone, contrast: ColorSchemeContrast) -> Color {
        switch tone {
        case .normal: Theme.Text.tertiary(contrast)
        case .warn: Theme.Colors.warn
        case .danger: Theme.Colors.danger
        }
    }

    /// The date led by "Stale", so the state is not carried by colour alone.
    static func contactAccessibilityValue(_ device: FleetDevice, rule: StaleRule) -> String {
        let text = DeviceColumns.text(.lastContact, of: device)
        return contactTone(device, rule: rule) == .normal ? text : L("Stale, \(text)")
    }

    // MARK: - Risk

    static func riskTone(for level: DeviceRisk.Level) -> Pill.Tone {
        switch level {
        case .clean: .teal
        case .low: .muted
        case .medium: .gold
        case .high: .warn
        case .critical: .danger
        }
    }

    static func riskPillText(_ level: DeviceRisk.Level) -> String { level.displayLabel }

    /// The level and the score ("High · 72"); the level alone without a score.
    static func priorityRiskBadgeText(_ device: FleetDevice) -> String {
        DeviceColumns.riskText(device)
    }

    /// The list offers Jamf Security Cloud's risk beside this one, so hover says whose it is.
    static func riskHelp(_ device: FleetDevice) -> String {
        L("\(ProductName.display) risk: \(priorityRiskBadgeText(device))")
    }
}

#if DEBUG
#Preview("Device cells: no serial, OS or user") {
    var bare = FleetDevice(
        key: "b", source: .jamfProComputer, platform: .macOS, name: "Lab-Mac-07",
        sourceID: "31", collected: DemoData.referenceDate)
    bare.staleAge = .days(95)
    bare.reasons = [.stale]
    let columns: [DeviceColumn] = [.name, .serial, .os, .user, .model, .lastContact]
    return HStack(spacing: 12) {
        ForEach(columns, id: \.self) {
            DeviceCell(column: $0, device: bare, staleRule: StaleRule(days: 30))
        }
    }
    .padding()
    .frame(width: PageScaffold<EmptyView>.minSupportedWidth)
    .preferredColorScheme(.dark)
}

#Preview("Device cells") {
    let rule = StaleRule(days: 30)
    var stale = FleetDevice(
        key: "a", source: .jamfProComputer, platform: .macOS, name: "Design-MBP-14",
        sourceID: "12", collected: DemoData.referenceDate)
    stale.serial = "C02XK1ZZJGH5"
    stale.osVersion = "15.6"
    stale.staleAge = .days(200)
    stale.reasons = [.stale]
    stale.riskLevel = .high
    stale.riskScore = 72
    stale.lastContact = LastContact(
        date: DemoData.referenceDate.addingTimeInterval(-200 * 86_400), kind: .checkIn)
    stale.readings[.fileVault] = .value(FleetDevice.off)
    let columns: [DeviceColumn] = [.name, .serial, .os, .lastContact, .risk, .fact(.fileVault)]
    return VStack(alignment: .leading, spacing: 12) {
        HStack(spacing: 12) {
            ForEach(columns, id: \.self) { DeviceCell(column: $0, device: stale, staleRule: rule) }
        }
        HStack(spacing: 12) {
            ForEach(DevicePlatform.allCases, id: \.self) { DevicePlatformGlyph(platform: $0) }
        }
    }
    .padding()
    .frame(width: PageScaffold<EmptyView>.minSupportedWidth)
    .preferredColorScheme(.dark)
}
#endif

/// The small outlined device in a rounded tile that leads a name cell. Decorative: the Platform
/// column says the same in words. Neutral, since status colors are for status only.
struct DevicePlatformGlyph: View {
    let platform: DevicePlatform

    var body: some View {
        Image(systemName: Self.symbol(platform))
            .font(.system(size: 11))
            .foregroundStyle(Theme.Text.secondary)
            .frame(width: 22, height: 22)
            .background(Theme.Surface.quiet,
                        in: RoundedRectangle(cornerRadius: Theme.Metrics.buttonRadius,
                                             style: .continuous))
            .accessibilityHidden(true)
    }

    /// All SF Symbols 2 (macOS 11) except `visionpro` (macOS 14); `unknown` gets a generic tile.
    static func symbol(_ platform: DevicePlatform) -> String {
        switch platform {
        case .macOS: "laptopcomputer"
        case .iPadOS: "ipad"
        case .iOS: "iphone"
        case .tvOS: "appletv"
        case .visionOS: "visionpro"
        case .watchOS: "applewatch"
        case .unknown: "questionmark.square.dashed"
        }
    }
}
