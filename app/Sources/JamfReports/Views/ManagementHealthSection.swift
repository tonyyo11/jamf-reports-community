import SwiftUI

/// The "Management health" card on the Audit screen (`ManagementCard`): one row per finding
/// with its Mac count and denominator, grouped Gaps, Warnings and Counts, then the neutral
/// on/off settings and the Automated Device Enrollment token. A gap or warning row opens
/// Computers on the Management filter. Draws nothing without a card.
struct ManagementHealthSection: View {
    let card: ManagementCard?

    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiate

    var body: some View {
        if let card, !card.isEmpty {
            Card(padding: 0) {
                VStack(alignment: .leading, spacing: 0) {
                    SectionHeader(title: L("Management health")).padding(16)
                    if let note = card.inventoryNote { noteText(note) }
                    group(L("Gaps"), card.gaps)
                    group(L("Warnings"), card.warnings)
                    group(L("Counts"), card.counts)
                    group(L("Settings"), card.settings)
                    tokenGroup(card)
                    if let net = card.safetyNet { safetyNetGroup(net) }
                }
            }
        }
    }

    @ViewBuilder
    private func group(_ title: String, _ rows: [ManagementCard.Row]) -> some View {
        if !rows.isEmpty {
            caption(title)
            ForEach(rows) { row in rowView(row) }
        }
    }

    @ViewBuilder
    private func tokenGroup(_ card: ManagementCard) -> some View {
        if !card.tokens.isEmpty || card.tokenNote != nil {
            caption(L("Automated Device Enrollment token"))
            ForEach(card.tokens) { row in rowView(row) }
            if let note = card.tokenNote { noteText(note) }
        }
    }

    /// Macs, not "N of M Macs": some are not in inventory. Finding A opens Computers on the
    /// No prestage filter with the stamps of the lists it came from; finding B is listed only,
    /// since those Macs have no Computers record.
    @ViewBuilder
    private func safetyNetGroup(_ net: EnrollmentSafetyNet) -> some View {
        caption(EnrollmentSafetyNet.title)
        if let note = net.sectionNote { noteText(note) }
        if case .notJudged(let reason) = net.noPrestage, net.section == .judged {
            noteText(L("\(EnrollmentSafetyNet.noPrestageTitle): \(reason)"))
        } else if net.noPrestage == .judged {
            let count = net.noPrestageDevices.count
            let row = ManagementCard.Row(
                id: "safetyNet.noPrestage", title: EnrollmentSafetyNet.noPrestageTitle,
                value: count == 1 ? L("1 Mac") : L("\(count) Macs"),
                tone: count > 0 ? .gap : .neutral,
                breakdown: net.noPrestageSerialsLine,
                opens: net.noPrestageQuery)
            rowView(row)
        }
        if net.section == .judged {
            let count = net.setupStartedDevices.count
            rowContent(ManagementCard.Row(
                id: "safetyNet.setupStarted", title: EnrollmentSafetyNet.setupStartedTitle,
                value: count == 1 ? L("1 Mac") : L("\(count) Macs"),
                tone: count > 0 ? .gap : .neutral,
                breakdown: net.setupStartedSerialsLine))
        }
        ForEach(net.factLines, id: \.self) { line in noteText(line) }
    }

    private func noteText(_ note: String) -> some View {
        Text(note)
            .font(.footnote)
            .foregroundStyle(Theme.Text.tertiary(contrast))
            .padding(.horizontal, 16).padding(.vertical, 8)
    }

    private func caption(_ title: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Divider().background(Theme.Colors.hairline)
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(Theme.Text.tertiary(contrast))
                .padding(.horizontal, 16).padding(.top, 10).padding(.bottom, 2)
                .accessibilityAddTraits(.isHeader)
        }
    }

    @ViewBuilder
    private func rowView(_ row: ManagementCard.Row) -> some View {
        if let query = row.opens {
            Button { query.open() } label: { rowContent(row) }
                .buttonStyle(.plain)
                .help(L("Open Devices filtered to these Macs."))
                .accessibilityHint(L("Opens Devices filtered to these Macs."))
        } else {
            rowContent(row)
        }
    }

    private func rowContent(_ row: ManagementCard.Row) -> some View {
        let pills = [ManagementCard.Tone.gap, .warning].map(Self.pillText)
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: Self.rowSpacing) {
                let gutter = Self.gutter(pills: pills, glyph: differentiate)
                if row.tone == .neutral {
                    Color.clear.frame(width: gutter, height: 1)
                } else {
                    Pill(text: Self.pillText(row.tone), tone: Self.pillTone(row.tone))
                        .frame(width: gutter, alignment: .leading)
                }
                Text(row.title)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Theme.Colors.fg)
                Spacer()
                Text(row.value).font(.footnote.monospacedDigit())
                    .foregroundStyle(Theme.Colors.fg2)
                if row.opens != nil {
                    Image(systemName: "chevron.right")
                        .font(.caption2).foregroundStyle(Theme.Text.tertiary(contrast))
                        .accessibilityHidden(true)
                }
            }
            if let breakdown = row.breakdown {
                Text(breakdown)
                    .font(.caption)
                    .foregroundStyle(Theme.Text.tertiary(contrast))
                    .padding(.leading, Self.breakdownIndent(pills: pills, glyph: differentiate))
                    .textSelection(.enabled)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private static let rowSpacing: CGFloat = 10

    /// One gutter for every row, as wide as its widest pill (French "AVERTISSEMENT"); 86 pt holds
    /// the English ones.
    static func gutter(pills: [String], glyph: Bool) -> CGFloat {
        PageTableMetrics.pillColumn(pills, floor: 86, glyph: glyph)
    }

    /// Where a row's breakdown line starts: under the title, one row spacing past the gutter.
    static func breakdownIndent(pills: [String], glyph: Bool) -> CGFloat {
        gutter(pills: pills, glyph: glyph) + rowSpacing
    }

    static func pillText(_ tone: ManagementCard.Tone) -> String {
        switch tone {
        case .gap: L("GAP")
        case .warning: L("WARNING")
        case .neutral: ""
        }
    }

    static func pillTone(_ tone: ManagementCard.Tone) -> Pill.Tone {
        switch tone {
        case .gap: .danger
        case .warning: .warn
        case .neutral: .muted
        }
    }
}

#if DEBUG
#Preview("Management health, breakdown lines") {
    ManagementHealthSection(card: DemoData.managementCard)
        .padding(16)
        .frame(width: PageScaffold<EmptyView>.minSupportedWidth)
        .background(Theme.Colors.winBG)
        .preferredColorScheme(.dark)
}
#endif
