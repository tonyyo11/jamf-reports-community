import SwiftUI

/// Fleet's device tiles (mobile spec M6) from the latest summary's maps. Draws
/// nothing for a summary that carries none of them.
struct FleetDeviceMapsSection: View {
    let summary: DailySummary?
    var isSchool = false
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let tiles = FleetDeviceMapTile.tiles(summary, isSchool: isSchool)
        if !tiles.isEmpty {
            EqualHeightTileGrid(minTileWidth: 220) {
                ForEach(tiles, id: \.title) { tile in
                    Card(padding: 16) {
                        VStack(alignment: .leading, spacing: 8) {
                            SectionHeader(title: tile.title, style: .headline)
                            ForEach(tile.rows, id: \.label) { row in rowButton(row) }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    }
                }
            }
        }
    }

    private func rowButton(_ row: FleetDeviceMapTile.Row) -> some View {
        Button { row.query.open() } label: {
            HStack {
                Text(row.label)
                    .font(.callout)
                    .foregroundStyle(Theme.Colors.fg2)
                Spacer(minLength: 8)
                Mono(text: "\(row.count)", color: Theme.Colors.fg)
                Image(systemName: "chevron.right")
                    .font(.caption2)
                    .foregroundStyle(Theme.Text.tertiary(contrast))
                    .accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // A label on the Button itself keeps its press action for VoiceOver.
        .accessibilityLabel(Text(verbatim: "\(row.label): \(row.count)"))
        .accessibilityHint(L("Opens Devices filtered to these devices."))
        .help(L("Opens Devices filtered to these devices."))
    }
}
