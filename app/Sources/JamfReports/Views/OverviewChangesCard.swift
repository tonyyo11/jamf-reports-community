import SwiftUI

/// The Overview's "Since last collect" section. A count above 0 opens the Macs behind it in
/// Computers (benchmark rules open Compliance Benchmarks, an agent row its card when the host
/// passes `onOpenAgent`); the rest, mobile rows included, are text. In each group the rows that
/// moved come first and the quiet ones fold behind one line; a worsening reads in the warn tone.
struct OverviewChangesCard: View {
    let changes: OverviewChanges
    /// Today's date as the summaries write it; the card names the day when it differs.
    let today: String
    /// Opens an agent's card; nil on a host that has none (School, Present).
    var onOpenAgent: ((String) -> Void)? = nil
    @Environment(\.colorSchemeContrast) private var contrast
    /// Optional: the Present window draws this card and supplies no store.
    @Environment(WorkspaceStore.self) private var workspace: WorkspaceStore?

    var body: some View {
        Card(padding: 18) {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    SectionHeader(title: OverviewSection.changes.title)
                    if changes.day != today {
                        Text(L("From the summary of \(IssuesBlockText.day(changes.day))"))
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
                if !macRows.isEmpty {
                    if let since = changes.computersSince {
                        caption(L("Macs compared with \(IssuesBlockText.day(since))"))
                    }
                    group(macRows, since: changes.computersSince)
                }
                if !changes.patchRows.isEmpty {
                    Text(changes.patchScanDay.map {
                        L("Since the last patch scan (\(IssuesBlockText.day($0)))")
                    } ?? L("Since the last patch scan"))
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Theme.Colors.fg)
                    group(changes.patchRows, since: changes.patchSince)
                }
                if !changes.agents.isEmpty {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("Agent coverage"))
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(Theme.Colors.fg)
                        if let since = changes.agentsSince {
                            caption(L("Compared with \(IssuesBlockText.day(since))"))
                        }
                    }
                    group(changes.agents, since: changes.agentsSince)
                }
                if let mobile = changes.mobile {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("Mobile devices"))
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(Theme.Colors.fg)
                        caption(L("\(IssuesBlockText.day(mobile.day)) compared with \(IssuesBlockText.day(mobile.earlier))"))
                    }
                    group(mobile.rows, since: mobile.earlier, unlinked: .mobileChange)
                }
            }
        }
    }

    private func caption(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(Theme.Text.tertiary(contrast))
    }

    /// The rows that moved, then the quiet ones behind one line: "No change since Dec 12" when
    /// nothing in the group moved, "3 more unchanged" otherwise.
    @ViewBuilder
    private func group(
        _ all: [OverviewChanges.Row], since: String?, unlinked: CountHelp? = nil
    ) -> some View {
        let (moved, quiet) = OverviewChanges.split(all)
        if !moved.isEmpty { rows(moved, unlinked: unlinked) }
        if !quiet.isEmpty {
            DisclosureGroup {
                rows(quiet, unlinked: unlinked).padding(.top, 6)
            } label: {
                caption(OverviewChanges.foldLabel(
                    quiet: quiet.count, anyMoved: !moved.isEmpty,
                    since: since.map { IssuesBlockText.day($0) }))
            }
        }
    }

    /// `unlinked` explains the rows that open nothing, when they are device counts.
    private func rows(_ rows: [OverviewChanges.Row], unlinked: CountHelp? = nil) -> some View {
        EqualHeightTileGrid(minTileWidth: 180, spacing: 8) {
            ForEach(rows) { row in
                if let agent = row.agent, let onOpenAgent, !changes.linksRemoved {
                    Button { onOpenAgent(agent) } label: { rowContent(row, linked: true) }
                        .buttonStyle(.plain)
                        .accessibilityElement(children: .combine)
                        .accessibilityHint(L("Open \(agent)"))
                } else if let info = Self.navigation(
                    for: row, opensDeviceList: workspace?.opensDeviceList ?? false) {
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
        let worse = row.worse && !row.quiet
        return HStack {
            Text(row.label)
                .font(.footnote)
                .foregroundStyle(Theme.Text.secondary)
            Spacer(minLength: 8)
            if worse {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.caption2)
                    .foregroundStyle(Theme.Colors.warn)
                    .accessibilityLabel(L("Worse"))
            }
            Text(row.value)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(worse ? Theme.Colors.warn
                    : linked ? Theme.Colors.goldBright : Theme.Colors.fg)
                .monospacedDigit()
            if linked {
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(Theme.Colors.fgMuted)
            }
        }
        .contentShape(Rectangle())
    }
}

#if DEBUG
/// The card over the demo fleet's changes, dark, at the minimum page width. Read on a later day
/// than the summary's, it adds the "From the summary of" line; `listAlone` names both days the
/// computers list alone placed.
@MainActor
func changesCardPreview(readOnSummaryDay: Bool, listAlone: Bool = false) -> some View {
    let workspace = WorkspaceStore(demoMode: true)
    var changes = DemoData.overviewChanges(for: workspace.profile, format: .standard)
    if listAlone, let demo = changes {
        var computers = demo.computers
        computers?.unkeyedDays = [demo.day, demo.computersSince].compactMap { $0 }
        changes = OverviewChanges(
            day: demo.day, computers: computers, benchmarks: demo.benchmarks, patch: demo.patch,
            agents: demo.agents, agentsSince: demo.agentsSince, mobile: demo.mobile)
    }
    return Group {
        if let changes {
            OverviewChangesCard(
                changes: changes,
                today: readOnSummaryDay
                    ? changes.day : SummaryJSONParser.dateFormatter.string(from: Date()))
        }
    }
    .padding(Theme.Metrics.pagePadH)
    .environment(workspace)
    .frame(width: PageScaffold<EmptyView>.minSupportedWidth)
    .background(Theme.Colors.winBG)
    .preferredColorScheme(.dark)
}

#Preview("Overview: Since last collect") { changesCardPreview(readOnSummaryDay: true) }
#Preview("Since last collect, read a day later") { changesCardPreview(readOnSummaryDay: false) }
#Preview("Since last collect, days placed by the list alone") {
    changesCardPreview(readOnSummaryDay: true, listAlone: true)
}
#endif
