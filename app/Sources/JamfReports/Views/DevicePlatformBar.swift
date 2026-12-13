import SwiftUI

/// One stacked bar of the fleet by platform with a count under it, inside the Overview's
/// Devices tile. A share is shown only for a platform with a tenth of the fleet or more.
struct DevicePlatformBar: View {
    let breakdown: DevicePlatformBreakdown
    /// The list a legend item opens (Fleet); nil leaves the bar one decorative element, as on
    /// the Overview's Devices tile, where it sits inside the tile's own button.
    var opens: ((DevicePlatformBreakdown.Segment) -> DeviceQuery?)? = nil
    @Environment(\.percentFormat) private var percentFormat
    @Environment(\.colorSchemeContrast) private var contrast

    private func color(_ segment: DevicePlatformBreakdown.Segment) -> Color {
        let slot = DevicePlatformBreakdown.order.firstIndex(of: segment.key) ?? 0
        return Color(hex: ChartPalette.hex(slot: slot, scheme: .dark))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            GeometryReader { proxy in
                let gap: CGFloat = 2
                let free = proxy.size.width - gap * CGFloat(breakdown.segments.count - 1)
                HStack(spacing: gap) {
                    ForEach(breakdown.segments) { segment in
                        // A platform with a handful of devices still gets a visible sliver.
                        color(segment)
                            .frame(width: max(4, free * breakdown.share(of: segment) / 100))
                    }
                }
                .frame(width: proxy.size.width, alignment: .leading)
                .clipShape(Capsule())
            }
            .frame(height: 8)
            .accessibilityHidden(true)

            WrappingRow(spacing: 14, lineSpacing: 6) {
                ForEach(breakdown.segments) { segment in legendItem(segment) }
            }
        }
        .padding(.top, 4)
        .modifier(DecorativeBar(linked: opens != nil, label: breakdown.spokenText))
    }

    @ViewBuilder private func legendItem(_ segment: DevicePlatformBreakdown.Segment) -> some View {
        if let opens {
            if let query = opens(segment) {
                Button { query.open() } label: {
                    HStack(spacing: 5) {
                        legendLabel(segment)
                        Image(systemName: "chevron.right")
                            .font(.caption2)
                            .foregroundStyle(Theme.Text.tertiary(contrast))
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(L("\(segment.label), \(segment.count), opens Devices"))
                .accessibilityAddTraits(.isButton)
                .help(L("Opens Devices filtered to these devices."))
            } else {
                legendLabel(segment)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(verbatim: "\(segment.label), \(segment.count)"))
                    .help(L("These devices report no platform the device list can filter by."))
            }
        } else {
            legendLabel(segment)
        }
    }

    private func legendLabel(_ segment: DevicePlatformBreakdown.Segment) -> some View {
        HStack(spacing: 5) {
            Circle().fill(color(segment)).frame(width: 7, height: 7)
            Text(segment.label)
                .font(.caption)
                .foregroundStyle(Theme.Colors.fgMuted)
            Text(legendValue(segment))
                .font(Theme.Fonts.mono(11, weight: .semibold))
                .foregroundStyle(Theme.Colors.fg)
                .monospacedDigit()
        }
        .lineLimit(1)
        .fixedSize()
    }

    private func legendValue(_ segment: DevicePlatformBreakdown.Segment) -> String {
        let share = breakdown.share(of: segment)
        return share >= 10 ? "\(segment.count) · \(percentFormat.text(share))" : "\(segment.count)"
    }
}

/// Unlinked, the bar and its legend read as one element; linked, each legend item is its own.
private struct DecorativeBar: ViewModifier {
    let linked: Bool
    let label: String

    func body(content: Content) -> some View {
        if linked {
            content.accessibilityElement(children: .contain)
        } else {
            content
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(L("Devices by platform: \(label)"))
        }
    }
}

#if DEBUG
#Preview("Devices by platform") {
    if let breakdown = DevicePlatformBreakdown.build(
        computers: 524, mobile: 25, formFactors: ["iPad": 18, "iPhone": 5, "Apple TV": 2]) {
        StatTile(label: "Devices", value: "549", sub: "524 computers · 25 mobile",
                 footer: AnyView(DevicePlatformBar(breakdown: breakdown)))
            .frame(width: PageScaffold<EmptyView>.minSupportedWidth - 56)
            .padding()
            .preferredColorScheme(.dark)
    }
}
#endif
