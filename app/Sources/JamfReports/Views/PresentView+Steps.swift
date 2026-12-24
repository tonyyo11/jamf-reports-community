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
            if let adoption = snapshot.adoption {
                PresentAdoptionImage(
                    png: snapshot.adoptionImage, chart: SlideImage.chart(from: adoption))
            }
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
                Self.statTile(tile)
                    .modifier(StatTileHealthModifier(figure: tile.figure))
            }
        }
    }

    /// Present never draws trend lines, whatever the Settings switch says.
    static func statTile(_ tile: PresentTile) -> StatTile {
        StatTile(figure: tile.figure, caption: tile.caption, showsTrendLine: false)
    }
}

/// The workbook's macOS adoption chart, drawn as its slide image when the snapshot was made.
struct PresentAdoptionImage: View {
    let png: Data?
    let chart: SlideChart

    var body: some View {
        Card(padding: 18) {
            VStack(alignment: .leading, spacing: 12) {
                image
                SlideImageActions(chart: png == nil ? nil : chart, png: png)
            }
        }
    }

    @ViewBuilder
    private var image: some View {
        if let image = png.flatMap(NSImage.init(data:)) {
            Image(nsImage: image)
                .resizable()
                .scaledToFit()
                // Short enough that the parts below it stay in a projector-sized window.
                .frame(maxWidth: .infinity, maxHeight: 420)
                .accessibilityLabel(L("macOS adoption by major version"))
        } else {
            Text("The macOS adoption chart couldn't be drawn.")
                .foregroundStyle(Theme.Text.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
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
                    options: TrendRange.allCases.map { ($0, $0.label, nil) },
                    spokenLabel: \.spokenLabel)
                .fixedSize()
            }
            if let model = session.heroModel {
                HeroSelectionHost(resetOn: [model.metric.rawValue, model.range.rawValue]) {
                    TrendsHeroChart(model: model, selection: $0, actions: nil)
                }
                SlideImageActions(chart: SlideImage.chart(from: session))
            }
        }
    }
}

/// Save image for slide and Copy description (D8) under a Present chart. The image and the
/// description are English; disabled when there is nothing to draw.
struct SlideImageActions: View {
    let chart: SlideChart?
    /// The image already drawn, if any; otherwise it is drawn when saved.
    var png: Data? = nil
    @State private var saveError: String?

    var body: some View {
        HStack(spacing: 12) {
            PNPButton(title: L("Save image for slide"), icon: "square.and.arrow.down") {
                Task { await save() }
            }
            PNPButton(title: L("Copy description"), icon: "doc.on.doc", style: .ghost) {
                if let chart { SystemActions.copyToClipboard(SlideImage.describe(chart)) }
            }
            if let saveError {
                Text(saveError)
                    .font(.callout)
                    .foregroundStyle(Theme.Colors.danger)
                    .lineLimit(2)
            }
        }
        .disabled(chart == nil)
        .announces(saveError)
    }

    /// The panel opens on the Present window (the shared screen), in the Desktop folder, named
    /// by the chart and its date only (spec §7, D7).
    private func save() async {
        guard let chart else { return }
        saveError = nil
        guard let data = png ?? SlideImage.render(chart) else {
            saveError = L("Could not render the chart for export.")
            return
        }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = SlideImage.fileName(chart)
        panel.directoryURL = FileManager.default.urls(
            for: .desktopDirectory, in: .userDomainMask).first
        let response: NSApplication.ModalResponse
        if let window = NSApp.keyWindow {
            response = await panel.beginSheetModal(for: window)
        } else {
            response = panel.runModal()
        }
        guard response == .OK, let url = panel.url else { return }
        do {
            try data.write(to: url, options: .atomic)
            AccessibilityNotification.Announcement(L("Saved")).post()
        } catch {
            AppLogger.ui.error(
                "SlideImageActions: write failed — \(error.englishDescription, privacy: .private)")
            saveError = L("Could not save PNG: \(error.localizedDescription)")
        }
    }
}
