import SwiftUI

/// What a School device tile opens: every device, or the managed, supervised or stale ones
/// (`SchoolTileValues.query`).
enum SchoolDeviceFilter: String, CaseIterable, Identifiable {
    case all = "All", managed = "Managed", supervised = "Supervised", stale = "Stale"
    var id: String { rawValue }
}

/// The School device counts, on the School Overview and the Present walkthrough.
struct SchoolDeviceTiles: View {
    @Environment(\.percentFormat) private var percentFormat
    let values: SchoolTileValues
    /// The filters a tile may open; a screen that cannot apply one leaves its tile inert.
    var filters: Set<SchoolDeviceFilter> = Set(SchoolDeviceFilter.allCases)
    var opens: ((SchoolDeviceFilter) -> Void)? = nil

    var body: some View {
        let total = values.total
        EqualHeightTileGrid(minTileWidth: 200) {
            StatTile(label: L("Devices"), value: "\(total)", sub: platformLine, fillsHeight: true,
                     action: action(.all, available: true),
                     actionHint: hint(.all, L("all devices")))
            StatTile(label: L("Managed"), value: values.managed.map { "\($0.met)" } ?? "—",
                     sub: values.managed.map { L("\(percent($0)) of devices reporting") }
                         ?? L("Not reported"),
                     fillsHeight: true,
                     action: action(.managed, available: values.managed != nil),
                     actionHint: hint(.managed, L("managed devices")))
            StatTile(label: L("Supervised"), value: values.supervised.map { "\($0.met)" } ?? "—",
                     sub: values.supervised.map { L("\(percent($0)) of managed devices reporting") }
                         ?? L("Not reported"),
                     fillsHeight: true,
                     action: action(.supervised, available: values.supervised != nil),
                     actionHint: hint(.supervised, L("supervised devices")))
            StatTile(label: L("Stale"),
                     value: values.stale.map { "\($0)" } ?? "—",
                     sub: staleSub,
                     fillsHeight: true,
                     action: action(.stale, available: values.stale != nil),
                     actionHint: hint(.stale, L("stale devices")))
        }
    }

    private func action(_ filter: SchoolDeviceFilter, available: Bool) -> (() -> Void)? {
        guard available, filters.contains(filter), let opens else { return nil }
        return { opens(filter) }
    }

    private func hint(_ filter: SchoolDeviceFilter, _ what: String) -> String? {
        opens != nil && filters.contains(filter) ? L("Opens Devices, showing \(what)") : nil
    }

    /// Every platform, Macs included (the issues block counts mobile apart). A device with no
    /// check-in date is neither stale nor fresh, so it is said apart; with none dated the tile
    /// says there is nothing to count.
    private var staleSub: String {
        guard values.stale != nil else { return L("No check-in dates reported") }
        let rule = L("All platforms · no check-in for more than \(values.staleDays) days")
        return values.undated > 0
            ? rule + " · " + L("\(values.undated) with no check-in date") : rule
    }

    private var platformLine: String {
        let parts = values.platformCounts.map { "\($0.count) \(LShown($0.platform))" }
        return parts.isEmpty ? L("None collected") : parts.joined(separator: " · ")
    }

    private func percent(_ share: MobileSummary.Share) -> String {
        percentFormat.text(share.met, of: share.of)
    }
}

#if DEBUG
#Preview("School device tiles") {
    pagePreview(
        SchoolDeviceTiles(values: SchoolTileValues(
            total: 1240,
            platformCounts: [.init(platform: "iPadOS", count: 880), .init(platform: "macOS", count: 360)],
            managed: .init(met: 1180, of: 1240), supervised: .init(met: 960, of: 1180),
            stale: 37, undated: 12, staleDays: 14))
        .padding(Theme.Metrics.pagePadH),
        workspace: WorkspaceStore(demoMode: true))
}

#Preview("School device tiles, not reported") {
    pagePreview(
        SchoolDeviceTiles(values: SchoolTileValues(
            total: 0, platformCounts: [], managed: nil, supervised: nil, stale: nil, staleDays: 30))
        .padding(Theme.Metrics.pagePadH))
}

/// Devices that report no check-in date at all: the Stale tile has nothing to count.
#Preview("School device tiles, no check-in dates") {
    pagePreview(
        SchoolDeviceTiles(values: SchoolTileValues(
            total: 240, platformCounts: [.init(platform: "iPadOS", count: 240)],
            managed: .init(met: 240, of: 240), supervised: .init(met: 200, of: 240),
            stale: nil, undated: 240, staleDays: 30))
        .padding(Theme.Metrics.pagePadH),
        workspace: WorkspaceStore(demoMode: true))
}
#endif
