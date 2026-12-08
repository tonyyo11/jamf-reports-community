import SwiftUI

/// The "Management settings" card on the Audit screen: which setting groups changed in the
/// last 30 days, how many did not, and why any other group says nothing. It shows no values
/// (the workbook tab has them) and judges none. Copy is a DRAFT for the visual pass.
struct ManagementSettingsSection: View {
    let settings: ManagementSettings?
    let mobileOnly: Bool
    var now = Date()

    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        if let settings {
            let lines = Self.lines(settings, mobileOnly: mobileOnly, now: now)
            if !lines.isEmpty {
                Card(padding: 0) {
                    VStack(alignment: .leading, spacing: 0) {
                        SectionHeader(title: L("Management settings")).padding(16)
                        Divider().background(Theme.Colors.hairline)
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(lines, id: \.self) { line in
                                Text(line).font(.footnote)
                                    .foregroundStyle(Theme.Colors.fg2)
                                    .textSelection(.enabled)
                            }
                        }
                        .padding(.horizontal, 16).padding(.vertical, 12)
                    }
                }
            }
        }
    }

    /// Changed groups first, then the unchanged count, then every other group's state.
    nonisolated static func lines(
        _ settings: ManagementSettings, mobileOnly: Bool, now: Date
    ) -> [String] {
        var changed: [String] = []
        var unchanged = 0
        var other: [String] = []
        for state in settings.shown(mobileOnly: mobileOnly) {
            let name = LShown(state.group.name)
            let asOf = state.stale.map {
                " " + L("(as of \($0.formatted(date: .abbreviated, time: .omitted)))")
            } ?? ""
            if let values = state.values, values.historyRead,
               ManagementSettings.changedRecently(values.lastChanged, now: now),
               let date = values.lastChanged {
                let day = date.formatted(date: .abbreviated, time: .omitted)
                changed.append(L("\(name) changed on \(day)") + asOf)
            } else if let values = state.values, values.historyRead, state.stale == nil {
                unchanged += 1
            } else {
                other.append("\(name): \(ManagementSettings.historyText(state))" + asOf)
            }
        }
        if unchanged == 1 {
            changed.append(L("1 group unchanged in 30 days"))
        } else if unchanged > 1 {
            changed.append(L("\(unchanged) groups unchanged in 30 days"))
        }
        return changed + other
    }
}

#if DEBUG
#Preview("Management settings") {
    ManagementSettingsSection(
        settings: DemoData.managementSettings, mobileOnly: false, now: DemoData.referenceDate)
        .frame(width: PageScaffold<EmptyView>.minSupportedWidth)
        .padding()
        .preferredColorScheme(.dark)
}
#endif
