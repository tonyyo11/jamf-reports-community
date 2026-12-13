import Charts
import SwiftUI

// The supervision, enrolment, encryption and School cards Fleet draws from `FleetDeviceStore`,
// and the supervision and table helpers `MobileFleetView` shares with them. Every number is a
// `FleetCountRow`, so each opens the Devices list it counts.
extension FleetView {
    /// Blue vs orange stays apart for color-blind readers; warn is a status color, not a series.
    static func supervisionColor(for role: MobileFleetService.SupervisionRole) -> Color {
        switch role {
        case .supervised: return Theme.ChartColors.supervised
        case .unsupervised: return Theme.ChartColors.unsupervised
        // A mid grey rather than a hairline tone: at 12% white the slice
        // almost vanished, and selected it read dimmer than the dimmed ones.
        case .unmanaged: return Theme.Colors.fgMuted
        case .unknown: return Theme.Colors.fgMuted.opacity(0.45)
        }
    }

    /// The detail header's supervision pill. A device whose state the snapshot lacks is
    /// unknown, not unsupervised.
    static func supervisionPill(_ supervised: Bool?) -> (text: String, tone: Pill.Tone) {
        switch supervised {
        case true?: (L("Supervised"), .teal)
        case false?: (L("Unsupervised"), .warn)
        case nil: (L("Unknown"), .muted)
        }
    }

    /// The devices table's rows hold a Type pill, which makes them 26 pt.
    nonisolated static let deviceRowHeight: CGFloat = 26
    /// Text-only rows; 24 pt is the table's own row height.
    nonisolated static let profileRowHeight: CGFloat = 24

    /// A table's height for `rows` rows, at most `cap`. Past the last row the
    /// table draws empty striped rows that read as blank devices, so it stops
    /// at the rows it has; an empty list keeps one row's height under its
    /// header. Larger text makes rows taller than this, and they scroll.
    nonisolated static func tableHeight(rows: Int, rowHeight: CGFloat, cap: CGFloat) -> CGFloat {
        min(cap, PageTableMetrics.contentHeight(rows: rows, rowHeight: rowHeight))
    }
}

/// The store-backed cards in page order, or one loading card until the store and the counts
/// for its current devices have landed.
struct FleetStoreCards: View {
    let counts: FleetCounts?

    var body: some View {
        if let counts {
            ForEach(Array(counts.unreadable.enumerated()), id: \.offset) { _, line in
                InlineBanner(icon: "exclamationmark.triangle", tone: .warn) {
                    Text(line).font(.footnote).fixedSize(horizontal: false, vertical: true)
                }
            }
            if let school = counts.school { FleetSchoolTiles(counts: school) }
            if counts.fileVault != nil || counts.dataProtection != nil {
                FleetEncryptionCard(fileVault: counts.fileVault,
                                    dataProtection: counts.dataProtection)
            }
            if let supervision = counts.supervision { FleetSupervisionCard(card: supervision) }
            if let enrollment = counts.enrollment { FleetEnrollmentCard(card: enrollment) }
        } else {
            Card(padding: 18) {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Loading devices…").font(.callout)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

/// One linked count: label, count and share of `total`, opening the devices it counts.
struct FleetCountRowButton: View {
    let row: FleetCountRow
    let total: Int
    var swatch: Color? = nil
    @Environment(\.percentFormat) private var percentFormat
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        if let query = row.query {
            Button { query.open() } label: { content(chevron: true) }
                .buttonStyle(.plain)
                .disabled(row.count == 0)
                .accessibilityHint(L("Opens Devices filtered to these devices."))
                .help(L("Opens Devices filtered to these devices."))
        } else {
            content(chevron: false)
                .accessibilityElement(children: .combine)
                .help(row.help?.text ?? "")
        }
    }

    private func content(chevron: Bool) -> some View {
        let share = total > 0 ? Double(row.count) / Double(total) * 100 : 0
        return HStack(spacing: 10) {
                if let swatch {
                    RoundedRectangle(cornerRadius: 3).fill(swatch).frame(width: 12, height: 12)
                }
                Text(row.label)
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(Theme.Colors.fg)
                Spacer()
                Text("\(row.count)")
                    .font(Theme.Fonts.mono(12, weight: .semibold))
                    .foregroundStyle(Theme.Colors.fg2)
                    .monospacedDigit()
                Text(percentFormat.text(share))
                    .font(Theme.Fonts.mono(11))
                    .foregroundStyle(Theme.Text.tertiary(contrast))
                    .frame(minWidth: 48, alignment: .trailing)
                    .monospacedDigit()
                Image(systemName: "chevron.right")
                    .font(.caption2)
                    .foregroundStyle(Theme.Text.tertiary(contrast))
                    .opacity(chevron ? 1 : 0)
                    .accessibilityHidden(true)
            }
            .padding(.vertical, 3)
            .contentShape(Rectangle())
    }
}

/// A card's rows, or the line saying its fact was not collected.
struct FleetCardRows: View {
    let card: FleetCard
    var swatch: (FleetCountRow) -> Color? = { _ in nil }
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        switch card {
        case .rows(let rows, let total):
            VStack(alignment: .leading, spacing: 2) {
                ForEach(rows) { row in
                    FleetCountRowButton(row: row, total: total, swatch: swatch(row))
                }
            }
        case .notCollected(let line):
            Text(line)
                .font(.footnote)
                .foregroundStyle(Theme.Text.tertiary(contrast))
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct FleetEncryptionCard: View {
    let fileVault: FleetCard?
    let dataProtection: FleetCard?

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                SectionHeader(title: L("Encryption"))
                if let fileVault { group(L("FileVault"), fileVault) }
                if let dataProtection { group(L("Data protection"), dataProtection) }
            }
        }
    }

    private func group(_ title: String, _ card: FleetCard) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.footnote.weight(.semibold)).foregroundStyle(Theme.Colors.fg2)
            FleetCardRows(card: card)
        }
    }
}

struct FleetSupervisionCard: View {
    let card: FleetCard

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                SectionHeader(title: L("Supervision"), trailing: L("Managed posture"))
                HStack(alignment: .top, spacing: 28) {
                    if case .rows(let rows, _) = card, rows.contains(where: { $0.count > 0 }) {
                        donut(rows).frame(width: 180, height: 180)
                    }
                    FleetCardRows(card: card) { row in
                        MobileFleetService.SupervisionRole(rawValue: row.id)
                            .map(FleetView.supervisionColor)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    private func donut(_ rows: [FleetCountRow]) -> some View {
        Chart(rows.filter { $0.count > 0 }) { row in
            SectorMark(angle: .value("Count", Double(row.count)),
                       innerRadius: .ratio(0.62), angularInset: 1.6)
                .foregroundStyle(MobileFleetService.SupervisionRole(rawValue: row.id)
                    .map(FleetView.supervisionColor) ?? Theme.Colors.fgMuted)
                .accessibilityLabel(row.label)
                .accessibilityValue(
                    row.count == 1 ? L("\(row.count) device") : L("\(row.count) devices"))
        }
        .chartLegend(.hidden)
        .accessibilityLabel("Mobile fleet supervision breakdown")
    }
}

struct FleetEnrollmentCard: View {
    let card: FleetCard
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                SectionHeader(title: L("Enrollment Method"))
                if case .rows(let rows, _) = card, rows.isEmpty {
                    Text("No enrollment method values reported by Jamf Pro for this fleet.")
                        .font(.footnote)
                        .foregroundStyle(Theme.Text.tertiary(contrast))
                } else {
                    FleetCardRows(card: card)
                }
            }
        }
    }
}

/// The School Devices screen's Managed and Supervised tiles, from the store.
struct FleetSchoolTiles: View {
    let counts: FleetCounts.SchoolCounts
    @Environment(\.percentFormat) private var percentFormat

    var body: some View {
        EqualHeightTileGrid(minTileWidth: 200) {
            tile(counts.managed, of: counts.managedReporting,
                 sub: { L("\($0) of devices reporting") })
            tile(counts.supervised, of: counts.supervisedReporting,
                 sub: { L("\($0) of managed devices reporting") })
        }
    }

    private func tile(
        _ row: FleetCountRow, of reporting: Int, sub: (String) -> String
    ) -> some View {
        StatTile(
            label: row.label,
            value: reporting > 0 ? "\(row.count)" : "—",
            sub: reporting > 0
                ? sub(percentFormat.text(Double(row.count) / Double(reporting) * 100))
                : L("Not reported"),
            fillsHeight: true,
            action: reporting > 0 ? row.query.map { query in { query.open() } } : nil,
            actionHint: L("Opens Devices filtered to these devices."))
    }
}
