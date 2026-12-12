import SwiftUI

/// The Overview's "Since last collect" section. A count above 0 opens the Macs behind it in
/// Computers (benchmark rules open Compliance Benchmarks); the rest, mobile rows included, are
/// text.
struct OverviewChangesCard: View {
    let changes: OverviewChanges
    /// Today's date as the summaries write it; the card names the day when it differs.
    let today: String
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(WorkspaceStore.self) private var workspace

    var body: some View {
        Card(padding: 18) {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    SectionHeader(title: OverviewSection.changes.title)
                    if changes.day != today {
                        Text(L("From the summary of \(FleetInsightInput.safeDate(changes.day))"))
                            .font(.caption)
                            .foregroundStyle(Theme.Text.tertiary(contrast))
                    }
                }
                if let note = changes.computerNote {
                    Text(note)
                        .font(.footnote)
                        .foregroundStyle(Theme.Text.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                let macRows = changes.computerRows + [changes.benchmarkRow].compactMap { $0 }
                if !macRows.isEmpty { rows(macRows) }
                if !changes.patchRows.isEmpty {
                    Text(changes.patchScanDay.map {
                        L("Since the last patch scan (\(FleetInsightInput.safeDate($0)))")
                    } ?? L("Since the last patch scan"))
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Theme.Colors.fg)
                    rows(changes.patchRows)
                }
                if !changes.agents.isEmpty {
                    Text(L("Agent coverage"))
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Theme.Colors.fg)
                    rows(changes.agents)
                }
                if let mobile = changes.mobile {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("Mobile devices"))
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(Theme.Colors.fg)
                        Text(L("\(FleetInsightInput.safeDate(mobile.day)) compared with \(FleetInsightInput.safeDate(mobile.earlier))"))
                            .font(.caption)
                            .foregroundStyle(Theme.Text.tertiary(contrast))
                    }
                    rows(mobile.rows, unlinked: .mobileChange)
                }
            }
        }
    }

    /// `unlinked` explains the rows that open nothing, when they are device counts.
    private func rows(_ rows: [OverviewChanges.Row], unlinked: CountHelp? = nil) -> some View {
        EqualHeightTileGrid(minTileWidth: 180, spacing: 8) {
            ForEach(rows) { row in
                if let info = Self.navigation(
                    for: row, opensDeviceList: workspace.opensDeviceList) {
                    Button {
                        NotificationCenter.default.post(
                            name: .navigateToTab, object: nil, userInfo: info)
                    } label: {
                        rowContent(row, linked: true)
                    }
                    .buttonStyle(.plain)
                    .accessibilityElement(children: .combine)
                    .accessibilityHint(row.filter != nil
                        ? L("Show these Macs") : L("Open Compliance Benchmarks"))
                } else if let unlinked {
                    rowContent(row, linked: false).countHelp(unlinked)
                } else {
                    rowContent(row, linked: false)
                }
            }
        }
    }

    /// The `.navigateToTab` post for a row; nil for a row that is text only.
    /// Nil for a row that opens the device list where the workspace has none.
    static func navigation(
        for row: OverviewChanges.Row, opensDeviceList: Bool = true
    ) -> [String: String]? {
        if let filter = row.filter {
            guard opensDeviceList else { return nil }
            return DeviceQuery(platforms: [.macOS], predicates: [.change(filter)]).navigationUserInfo()
        }
        return row.opens.map { ["tab": $0.rawValue] }
    }

    private func rowContent(_ row: OverviewChanges.Row, linked: Bool) -> some View {
        HStack {
            Text(row.label)
                .font(.footnote)
                .foregroundStyle(Theme.Text.secondary)
            Spacer(minLength: 8)
            Text(row.value)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(linked ? Theme.Colors.goldBright : Theme.Colors.fg)
                .monospacedDigit()
            if linked {
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(Theme.Colors.fgMuted)
            }
        }
        .contentShape(Rectangle())
    }
}
