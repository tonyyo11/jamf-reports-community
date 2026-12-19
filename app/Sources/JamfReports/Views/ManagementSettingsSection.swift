import SwiftUI

/// The "Management settings" card on the Audit screen: which setting groups changed in the
/// last 30 days, how many did not, and why any other group says nothing. It shows no setting
/// values (the workbook tab has them), only the restricted-software record count, and judges
/// none. Copy is a DRAFT for the visual pass.
struct ManagementSettingsSection: View {
    let settings: ManagementSettings?
    let mobileOnly: Bool
    var now = Date()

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

    /// A count group's one line; nil for a group that is not one.
    nonisolated private static func countLine(_ state: ManagementSettings.GroupState) -> String? {
        guard let count = state.recordCount else { return nil }
        return count == 1
            ? L("Restricted software: \(count) record")
            : L("Restricted software: \(count) records")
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
            // A change a peer stamped after now shows as today.
            let day = state.values?.lastChanged
                .map { min($0, now).formatted(date: .abbreviated, time: .omitted) }
            guard let values = state.values else {
                other.append(L("\(name): \(ServerHealth.text(for: state.fact))") + asOf)
                continue
            }
            if let line = countLine(state) {
                other.append(line + asOf)
            } else if !state.group.hasHistory {
                other.append(L("\(name): no change history for this group") + asOf)
            } else if !values.historyRead {
                other.append(L("\(name): change history not read") + asOf)
            } else if let day,
                      ManagementSettings.changedRecently(values.lastChanged, now: now) {
                changed.append(L("\(name) changed on \(day)") + asOf)
            } else if state.stale == nil {
                unchanged += 1
            } else if let day {
                other.append(L("\(name) last changed on \(day)") + asOf)
            } else {
                other.append(L("\(name): no change recorded") + asOf)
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
        .frame(width: PageTableMetrics.pageTableWidth)
        .padding()
        .preferredColorScheme(.dark)
}
#endif
