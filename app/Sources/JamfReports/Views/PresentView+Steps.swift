import AppKit
import SwiftUI

/// Step 1, "Where we stand": snapshot values only, every tile inert.
struct PresentStandStep: View {
    let snapshot: PresentSnapshot

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            switch snapshot.kind {
            case .school:
                if let school = snapshot.school { SchoolDeviceTiles(values: school) }
            case .jamfPro:
                ForEach(snapshot.standParts, id: \.self) { part($0) }
            case .protectOnly, .otherProducts:
                if !snapshot.tiles.isEmpty { PresentTileGrid(tiles: snapshot.tiles) }
            }
        }
    }

    @ViewBuilder
    private func part(_ part: StandPart) -> some View {
        switch part {
        case .devices:
            if let devices = snapshot.devices {
                StatTile(
                    label: L("Devices"), value: "\(devices.computers + (devices.mobile ?? 0))",
                    sub: ScoreCardFigures.devicesCaption(
                        computers: devices.computers, mobile: devices.mobile))
                .lineLimit(1)
                .truncationMode(.tail)
            }
        case .scoreCards:
            PresentTileGrid(tiles: snapshot.scoreCards)
        case .adoption:
            if let adoption = snapshot.adoption { PresentAdoptionImage(figures: adoption) }
        case .mobileTiles:
            PresentTileGrid(tiles: snapshot.tiles)
        }
    }
}

struct PresentTileGrid: View {
    let tiles: [PresentTile]

    var body: some View {
        EqualHeightTileGrid(minTileWidth: 220) {
            ForEach(tiles) { tile in
                StatTile(figure: tile.figure, caption: tile.caption)
                    .modifier(StatTileHealthModifier(isDanger: tile.figure.isDanger))
            }
        }
    }
}

/// The workbook's macOS adoption chart, drawn as its slide image.
struct PresentAdoptionImage: View {
    let figures: AdoptionFigures
    @State private var image: NSImage?

    var body: some View {
        Card(padding: 18) {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFit()
                    // Short enough that the parts below it stay in a projector-sized window.
                    .frame(maxWidth: .infinity, maxHeight: 420)
                    .accessibilityLabel(L("macOS adoption by major version"))
            } else {
                ProgressView().frame(maxWidth: .infinity, minHeight: 200)
            }
        }
        .task(id: figures) {
            image = SlideImage.render(SlideImage.chart(from: figures)).flatMap(NSImage.init(data:))
        }
    }
}

/// Step 2, "What changed": the Overview's card over rows that carry no links.
struct PresentChangesStep: View {
    let changes: OverviewChanges
    let asOf: Date

    var body: some View {
        OverviewChangesCard(
            changes: changes, today: SummaryJSONParser.dateFormatter.string(from: asOf))
    }
}

/// Step 3, "Over time": the Trends hero chart over Present's private store, no actions.
struct PresentTrendStep: View {
    @Bindable var session: PresentSession
    let snapshot: PresentSnapshot

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 16) {
                Picker(L("Metric"), selection: $session.metric) {
                    ForEach(snapshot.trendMetrics) { metric in
                        Text(metric.displayLabel(snapshot.labels)).tag(Optional(metric))
                    }
                }
                .pickerStyle(.menu)
                .fixedSize()
                Spacer()
                SegmentedControl(
                    selection: $session.range,
                    options: TrendRange.allCases.map { ($0, $0.rawValue, nil) })
                .fixedSize()
            }
            if let model = session.heroModel {
                HeroSelectionHost(resetOn: [model.metric.rawValue, model.range.rawValue]) {
                    TrendsHeroChart(model: model, selection: $0, actions: nil)
                }
            }
        }
    }
}
