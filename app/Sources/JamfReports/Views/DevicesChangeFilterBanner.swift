import SwiftUI

/// Above the Devices list while a "Since last collect" count is open: what the list is,
/// and every way it can differ from the count (decision 2 of the B2c checklist).
struct DevicesChangeFilterBanner: View {
    let filter: ChangeFilter
    /// Nil while the snapshots are compared.
    let result: ChangeFilterResult?
    /// Macs from that comparison not in today's list; nil until the inventory has loaded.
    let notInList: Int?
    let onClear: () -> Void

    static let leftListLimit = 50

    var body: some View {
        InlineBanner(
            icon: "arrow.left.arrow.right", tone: .info,
            action: .init(label: L("Show all devices"), icon: "xmark", handler: onClear)
        ) {
            VStack(alignment: .leading, spacing: 4) {
                Text(Self.title(filter))
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Theme.Colors.fg)
                ForEach(Self.lines(result: result, notInList: notInList, kind: filter.kind), id: \.self) { line in
                    Text(line)
                        .font(.footnote)
                        .foregroundStyle(Theme.Text.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if case .left(let macs)? = result?.outcome {
                    leftList(macs)
                }
            }
        }
    }

    static func title(_ filter: ChangeFilter) -> String {
        guard let date = filter.baselineDate else { return filter.kind.label }
        return filter.kind.title(since: date.formatted(date: .abbreviated, time: .omitted))
    }

    /// The banner's notes, in order; each is decided here so tests read the same text.
    static func lines(
        result: ChangeFilterResult?, notInList: Int?, kind: ChangeKind
    ) -> [String] {
        guard let result else { return [L("Comparing snapshots…")] }
        var lines: [String] = []
        switch result.outcome {
        case .macs(let keys):
            lines.append(macsLine(macs: keys.count, failures: result.failures, kind: kind))
            if let notInList, notInList > 0 {
                lines.append(notInList == 1
                    ? L("1 Mac from that comparison is not in the current list")
                    : L("\(notInList) Macs from that comparison are not in the current list"))
            }
        case .left(let macs):
            lines.append(macs.count == 1
                ? L("1 Mac left since then; it is not in the current list")
                : L("\(macs.count) Macs left since then; they are not in the current list"))
        case .fileGone:
            lines.append(L("Snapshot no longer on disk"))
        case .unreadable(let reason):
            switch reason {
            case .tooLarge: lines.append(L("A snapshot could not be read: over the read limit"))
            case .undecodable: lines.append(L("A snapshot could not be read: it did not decode"))
            case .readError: lines.append(L("A snapshot could not be read"))
            }
        case .refused:
            lines.append(L("The data folder config.yaml names is not used on this Mac; Config Doctor says why"))
        case .cancelled:
            lines.append(L("Comparing snapshots…"))
        }
        if result.ruleChanged { lines.append(L("The rule changed since these counts")) }
        if let note = SnapshotFleetDrift.rowsAloneNote(days: result.unkeyedDays) {
            lines.append(note)
        }
        return lines
    }

    /// "4 Macs", or for a patch kind the failures behind them: policy failures for Macs that
    /// started failing, pairs for those no longer listed.
    static func macsLine(macs: Int, failures: Int?, kind: ChangeKind) -> String {
        guard let failures else { return macs == 1 ? L("1 Mac") : L("\(macs) Macs") }
        switch (kind == .patchNoLongerListed, macs == 1, failures == 1) {
        case (true, true, true): return L("1 Mac (1 pair no longer listed as failed)")
        case (true, true, false): return L("1 Mac (\(failures) pairs no longer listed as failed)")
        case (true, false, true): return L("\(macs) Macs (1 pair no longer listed as failed)")
        case (true, false, false):
            return L("\(macs) Macs (\(failures) pairs no longer listed as failed)")
        case (false, true, true): return L("1 Mac (1 policy failure)")
        case (false, true, false): return L("1 Mac (\(failures) policy failures)")
        case (false, false, true): return L("\(macs) Macs (1 policy failure)")
        case (false, false, false): return L("\(macs) Macs (\(failures) policy failures)")
        }
    }

    /// The removed Macs the banner names, and how many more there are.
    static func shownLeft(_ macs: [ComputerDates]) -> (shown: [ComputerDates], more: Int) {
        (Array(macs.prefix(leftListLimit)), max(macs.count - leftListLimit, 0))
    }

    private func leftList(_ macs: [ComputerDates]) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(Array(Self.shownLeft(macs).shown.enumerated()), id: \.offset) { _, mac in
                Text([
                    ConfigSchema.displayText(mac.name ?? ""),
                    ConfigSchema.displayText(mac.serial ?? ""),
                    mac.jamfID.map { L("Jamf ID \($0)") } ?? "",
                ].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.footnote.monospaced())
                    .foregroundStyle(Theme.Colors.fg)
                    .textSelection(.enabled)
            }
            if Self.shownLeft(macs).more > 0 {
                Text(L("and \(Self.shownLeft(macs).more) more"))
                    .font(.footnote)
                    .foregroundStyle(Theme.Text.secondary)
            }
        }
        .padding(.top, 2)
    }
}

#if DEBUG
/// The banner over a list of joined Macs, dark, at the minimum page width; `unkeyedDays` names
/// the days the computers list alone placed.
@MainActor
private func devicesChangeFilterBannerPreview(unkeyedDays: [String]) -> some View {
    DevicesChangeFilterBanner(
        filter: ChangeFilter(
            kind: .joined, currentStamp: "20261102T060000", baselineStamp: "20261101T060000",
            scope: RecordedFleetScope.unmanagedOut),
        result: ChangeFilterResult(
            outcome: .macs([MacKey(jamfID: "12", serial: "C02XK1A2B3C4"),
                            MacKey(jamfID: "37", serial: "C02XK5D6E7F8")]),
            unkeyedDays: unkeyedDays),
        notInList: nil, onClear: {})
        .padding(Theme.Metrics.pagePadH)
        .frame(width: PageScaffold<EmptyView>.minSupportedWidth)
        .background(Theme.Colors.winBG)
        .preferredColorScheme(.dark)
}

#Preview("Devices banner, two days placed by the list alone") {
    devicesChangeFilterBannerPreview(unkeyedDays: ["2026-11-02", "2026-11-01"])
}
#Preview("Devices banner, no day placed by the list alone") {
    devicesChangeFilterBannerPreview(unkeyedDays: [])
}
#endif
