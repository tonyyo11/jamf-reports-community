import SwiftUI
import Charts

extension OverviewView {
    // MARK: macOS distribution + Top failing rules

    /// Room a card header leaves at its trailing edge for the hover chevron `drillDownChrome`
    /// draws there (a 26 pt disc 10 pt in, less the card's 18 pt padding).
    private static let drillChevronRoom: CGFloat = 20

    /// Macs per macOS version. Live, from the inventory summary every collect
    /// writes; "current" is judged against the SOFA feed, the same way the On
    /// Current macOS score card is.
    var osDistributionCard: some View {
        Button {
            drill = .osDistribution
        } label: {
            Card(padding: Theme.Metrics.cardPad) {
                VStack(alignment: .leading, spacing: Theme.Metrics.cardContentGap) {
                    HStack {
                        SectionHeader(title: L("macOS Distribution"))
                        Spacer()
                        Pill(text: osVersionCount == 1 ? L("1 version") : L("\(osVersionCount) versions"),
                             tone: .muted)
                    }
                    .padding(.trailing, Self.drillChevronRoom)
                    HStack(alignment: .center, spacing: 18) {
                        donut
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(osCardRows) { o in
                                HStack(spacing: 8) {
                                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                                        .fill(Color(hex: o.colorHex))
                                        .frame(width: 8, height: 8)
                                    Text(o.version)
                                        .font(.footnote)
                                        .foregroundStyle(o.current
                                            ? Theme.Colors.fg : Theme.Text.tertiary(contrast))
                                    Spacer(minLength: 0)
                                    Mono(text: "\(o.count)")
                                    Text(percentFormat.text(o.pct))
                                        .font(Theme.Fonts.mono(11, weight: .semibold))
                                        .foregroundStyle(Theme.Colors.fg)
                                        .frame(minWidth: 44, alignment: .trailing)
                                }
                            }
                        }
                    }
                }
                // Fills the height a side-by-side pair offers; stacked, it is its own.
                .frame(maxHeight: .infinity, alignment: .top)
            }
            .drillDownChrome()
        }
        .buttonStyle(.plain)
        .help("Open macOS distribution details")
    }

    /// Rules failing on the most Macs. Live, from Compliance Benchmarks on a
    /// Platform API profile, or from the failures-list extension attribute.
    var failingRulesCard: some View {
        Button {
            drill = .failingRules
        } label: {
            Card(padding: Theme.Metrics.cardPad) {
                VStack(alignment: .leading, spacing: Theme.Metrics.cardContentGap) {
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 2) {
                            SectionHeader(title: L("Top Failing Rules"))
                            Text(failingRulesSubtitle(
                                baseline: failingRulesLabel, macsWithResults: failingRulesMacCount))
                                .font(.caption)
                                .foregroundStyle(Theme.Text.tertiary(contrast))
                        }
                        Spacer()
                        Pill(text: failingRuleTotal == 1 ? L("View 1 rule")
                             : L("View all \(failingRuleTotal) rules"), tone: .gold)
                    }
                    .padding(.trailing, Self.drillChevronRoom)
                    if let concentration = failingRulesConcentration {
                        Text(concentration)
                            .font(.callout)
                            .foregroundStyle(Theme.Colors.fg2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if failingRules.isEmpty {
                        Text("No rule is failing on any Mac that reported results.")
                            .font(.footnote)
                            .foregroundStyle(Theme.Text.tertiary(contrast))
                    } else {
                        failingRulesBars
                    }
                }
                .frame(maxHeight: .infinity, alignment: .top)
            }
            .drillDownChrome()
        }
        .buttonStyle(.plain)
        .help("Open failing rule details")
    }

    /// Centre label: the share on a current release, or — with no SOFA feed
    /// to judge currency — how many Macs the chart covers.
    private var donut: some View {
        let share = osCurrentShare
        let centre = share.map { percentFormat.text($0) } ?? "\(osDeviceCount)"
        let summary = share.map {
            L("macOS distribution donut chart: \(percentFormat.numberText($0)) percent of Macs are on the newest release of their macOS version")
        } ?? (osDeviceCount == 1 ? L("macOS distribution donut chart: 1 Mac")
            : L("macOS distribution donut chart: \(osDeviceCount) Macs"))
        return Chart(osCardRows) { o in
            SectorMark(
                angle: .value("Devices", o.pct),
                innerRadius: .ratio(0.62),
                outerRadius: .ratio(0.95),
                angularInset: 1.2
            )
            .foregroundStyle(Color(hex: o.colorHex))
        }
        .chartLegend(.hidden)
        .frame(width: 160, height: 160)
        .accessibilityLabel(summary)
        .overlay(
            VStack(spacing: 2) {
                Text(centre)
                    .font(Theme.Fonts.serif(deviceCountSize, weight: .bold))
                    .foregroundStyle(Theme.Colors.fg)
                Kicker(text: share == nil ? L("Macs") : L("On Current"), isHeading: false)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    // The hole is about 99 pt across and narrower below its centre, where this
                    // sits: a long translation wraps instead of crossing the ring.
                    .frame(maxWidth: 84)
            }
            .accessibilityHidden(true)
        )
        .accessibilityChartDescriptor(SectorChartDescriptor(
            title: L("macOS Distribution"),
            unit: "%",
            slices: osRows.map { .init(label: $0.version, value: $0.pct) },
            percentFormat: percentFormat
        ))
    }

    /// Lines a failing rule's ID may take. An ID is one unbroken token, so two lines split it
    /// mid-word; at ordinary sizes it takes one and is cut in the middle (its tooltip has the
    /// whole ID). At accessibility sizes it may wrap, as #118 let this card's labels reflow
    /// rather than clip.
    static func failingRuleLineLimit(for size: DynamicTypeSize) -> Int {
        size.isAccessibilitySize ? 2 : 1
    }

    /// The bars the card draws; the concentration line counts the same rules.
    static let failingRulesShown = 6

    private var failingRulesBars: some View {
        let rules = failingRules.prefix(Self.failingRulesShown)
        let maxFails = rules.map(\.fails).max() ?? 1
        return VStack(spacing: 8) {
            ForEach(Array(rules)) { r in
                HStack(spacing: 8) {
                    Text(r.ruleID)
                        .font(Theme.Fonts.mono(11.5))
                        .foregroundStyle(Theme.Colors.fg2)
                        .frame(width: 290, alignment: .leading)
                        .lineLimit(Self.failingRuleLineLimit(for: dynamicTypeSize))
                        .truncationMode(.middle)
                        .help(r.ruleID)
                    GeometryReader { geo in
                        let w = CGFloat(r.fails) / CGFloat(maxFails) * geo.size.width
                        ZStack(alignment: .leading) {
                            Capsule()
                                .fill(Color(nsColor: NSColor.alternatingContentBackgroundColors[1]))
                                .frame(height: 10)
                            Capsule().fill(Theme.Colors.gold).frame(width: w, height: 10)
                        }
                    }
                    .frame(height: 10)
                    Text("\(r.fails)")
                        .font(Theme.Fonts.mono(11.5, weight: .semibold))
                        .foregroundStyle(Theme.Colors.fg)
                        .frame(minWidth: 36, alignment: .trailing)
                }
            }
        }
    }

    // MARK: Security agents

    /// Coverage per agent listed under security_agents. Live, from the
    /// extension-attribute results; the grid wraps instead of squeezing five
    /// cards into a narrow window, and its rows share one height so a card
    /// with a "not installed" line no longer sits taller than the rest.
    var securityAgents: some View {
        Card(padding: Theme.Metrics.cardPad) {
            VStack(alignment: .leading, spacing: Theme.Metrics.cardContentGap) {
                HStack {
                    SectionHeader(title: L("Security Agents"))
                    Spacer()
                    Kicker(text: L("\(agents.count) tracked"), isHeading: false)
                }
                EqualHeightTileGrid(minTileWidth: 160, spacing: 10) {
                    ForEach(agents) { a in
                        Button {
                            drill = .securityAgent(a.name)
                        } label: {
                            agentCard(a)
                                .drillDownChrome()
                        }
                        .buttonStyle(.plain)
                        .help("Open \(a.displayName) details")
                    }
                }
                if !workspace.demoMode, !live.agentsWithoutValues.isEmpty {
                    Text("No values collected for \(Localization.joined(live.agentsWithoutValues)). Check that each column matches its extension attribute in Config.")
                        .font(.caption)
                        .foregroundStyle(Theme.Text.tertiary(contrast))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func agentCard(_ a: SecurityAgent) -> some View {
        AgentCardView(agent: a, fleetCount: overviewWholeFleetCount)
    }

    // MARK: Recent activity table

    /// The Macs that checked in most recently. Live, from the device
    /// inventory; a value the inventory does not carry shows "—", not a guess.
    var recentActivity: some View {
        Card(padding: 0) {
            VStack(spacing: 0) {
                HStack {
                    SectionHeader(title: L("Recent Activity"))
                    Spacer()
                    Pill(text: recentCountLabel, tone: .muted)
                    Button {
                        if let query = Self.recentActivityLink(
                            opensDeviceList: workspace.opensDeviceList) {
                            query.open()
                        } else {
                            drill = .recentActivity
                        }
                    } label: {
                        Text("View all")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(Theme.Colors.fg)
                            .padding(.horizontal, 8)
                            .frame(height: 22)
                            .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 6))
                            .overlay(
                                RoundedRectangle(cornerRadius: 6)
                                    .strokeBorder(Theme.Colors.hairlineStrong, lineWidth: 0.5)
                            )
                    }
                    .buttonStyle(.plain)
                }
                .padding(EdgeInsets(top: 14, leading: 18, bottom: 14, trailing: 18))
                Divider().background(Theme.Colors.hairlineStrong)
                recentTable()
            }
        }
    }

    /// Every Mac, newest contact first: the whole list the card's rows begin.
    static let recentActivityQuery = DeviceQuery(
        platforms: [.macOS], sort: DeviceSort(column: DeviceSort.lastContact, ascending: false))

    /// Nil where the workspace has no device list: "View all" drills into the card instead.
    static func recentActivityLink(opensDeviceList: Bool) -> DeviceQuery? {
        opensDeviceList ? recentActivityQuery : nil
    }

    private var recentCountLabel: String {
        let fleet = workspace.demoMode ? DemoData.totalDevices : overviewFleetCount
        let shown = recentRows.count
        if fleet > 0 { return fleet == 1 ? L("\(shown) of 1 Mac") : L("\(shown) of \(fleet) Macs") }
        return shown == 1 ? L("1 Mac") : L("\(shown) Macs")
    }

    /// Shared by the card and its drill-down.
    /// Sized to its rows, so a short list draws no empty striped rows.
    /// Recent Activity's Device, Failed Rules and Last Seen ideals. Failed Rules holds its PASS
    /// pill (German "BESTANDEN"); Last Seen holds the mark a stale date wears beside it; Device
    /// gives up what the seven then no longer fit of the page's table width, and keeps 84 while
    /// they do.
    nonisolated static func recentWidths(
        pass: String = L("PASS"), differentiate: Bool
    ) -> (device: CGFloat, failedRules: CGFloat, lastSeen: CGFloat) {
        let failed = PageTableMetrics.pillColumn([pass], floor: 44, glyph: differentiate)
        let lastSeen = 68 + StatusMark.width(differentiateWithoutColor: differentiate) + 4
        let left = PageTableMetrics.pageTableWidth
            - PageTableMetrics.columnsWidth([0, 80, 48, 56, 28, failed, lastSeen])
        return (min(84, left), failed, lastSeen)
    }

    /// The date, led by "Stale" for a Mac past the stale rule, so VoiceOver does not depend on
    /// the colour the date is drawn in.
    nonisolated static func lastSeenSpoken(_ row: RecentDeviceRow) -> String {
        let shown = shownOrDash(row.lastSeen)
        return row.isStale ? L("Stale, \(shown)") : shown
    }

    func recentTable() -> some View {
        let rows = recentRows
        let widths = Self.recentWidths(differentiate: differentiate)
        return Table(rows, selection: $activitySelection) {
            // Ideals equal the minimums: the table sizes to their sum and shares any spare
            // width out, so a larger ideal only made it scroll sideways in a narrow card. With
            // their spacing (`PageTableMetrics.columnsWidth`) the seven fit `pageTableWidth` at
            // 640 pt; Department is not drawn (the workbook keeps it).
            TableColumn("Device") { d in
                Text(Self.shownOrDash(d.name)).font(.callout.weight(.semibold)).lineLimit(1)
            }
            .width(min: widths.device, ideal: widths.device)
            TableColumn("Serial") { d in Mono(text: Self.shownOrDash(d.serial)) }
                .width(min: 80, ideal: 80)
            TableColumn("macOS") { d in Mono(text: Self.shownOrDash(d.os)) }
                .width(min: 48, ideal: 48)
            TableColumn("User") { d in
                Text(Self.shownOrDash(d.user)).font(.footnote).foregroundStyle(.cellSecondary)
                    .lineLimit(1)
            }
            .width(min: 56, ideal: 56)
            TableColumn("FV") { d in fileVaultMark(d.fileVault) }
                .width(28)
            TableColumn("Failed Rules") { d in failurePill(d.failedRules) }
                .width(min: widths.failedRules, ideal: widths.failedRules)
            TableColumn("Last Seen") { d in lastSeenCell(d) }
                .width(min: widths.lastSeen, ideal: widths.lastSeen)
        }
        .pageTableHeight(rows: rows.count, rowHeight: PageTableMetrics.activityRowHeight)
        .scrollContentBackground(.hidden)
        .contextMenu(forSelectionType: RecentDeviceRow.ID.self) { selection in
            if let id = selection.first, let device = rows.first(where: { $0.id == id }) {
                // A command that would copy an empty value is not offered.
                if Self.shownOrDash(device.serial) != "—" {
                    Button("Copy Serial Number") {
                        SystemActions.copyToClipboard(device.serial)
                    }
                }
                if Self.shownOrDash(device.user) != "—" {
                    Button("Copy User") {
                        SystemActions.copyToClipboard(device.user)
                    }
                }
                if let jamfID = device.numericJamfID,
                   let url = workspace.consoleURL(forComputerID: jamfID) {
                    Button("Open in Jamf Pro") {
                        SystemActions.open(url)
                    }
                }
            }
        }
    }

    /// A dash for a value the inventory does not carry, so no cell reads blank.
    nonisolated private static func shownOrDash(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespaces).isEmpty ? "—" : value
    }

    /// A stale date wears a warn mark (a triangle under Differentiate Without Color) beside its
    /// colour, so the state is not carried by the colour alone. Every row reserves the mark's
    /// room, so the dates keep one left edge.
    private func lastSeenCell(_ d: RecentDeviceRow) -> some View {
        HStack(spacing: 4) {
            if d.isStale {
                StatusMark(tone: .warn, word: nil)
            } else {
                Color.clear.frame(
                    width: StatusMark.width(differentiateWithoutColor: differentiate), height: 1)
            }
            Mono(
                text: Self.shownOrDash(d.lastSeen),
                color: d.isStale ? Theme.Colors.warn : Theme.Text.tertiary(contrast))
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Self.lastSeenSpoken(d))
        .help(d.isStale ? L("Stale") : "")
    }

    @ViewBuilder
    private func fileVaultMark(_ enabled: Bool?) -> some View {
        if let enabled {
            Image(systemName: enabled ? "checkmark" : "xmark")
                .foregroundStyle(enabled ? Theme.Colors.ok : Theme.Colors.danger)
                .font(.system(size: 11, weight: .bold))
                .accessibilityLabel(enabled ? L("FileVault on") : L("FileVault off"))
        } else {
            Mono(text: "—")
                .accessibilityLabel("FileVault state unknown")
        }
    }

    @ViewBuilder
    private func failurePill(_ count: Int?) -> some View {
        if let count {
            // A count is not a status: how many rules a Mac fails depends on the baseline's size.
            if count == 0 {
                Pill(text: L("PASS"), tone: .teal)
            } else {
                Pill(text: "\(count)", tone: .muted)
            }
        } else {
            Mono(text: "—")
                .accessibilityLabel("Failed rules not reported")
        }
    }
}

#if DEBUG
#Preview("Overview: macOS Distribution") { overviewSectionPreview(.osDistribution) }
#Preview("Overview: Top Failing Rules") { overviewSectionPreview(.topFailingRules) }
#Preview("Overview: Security Agents") { overviewSectionPreview(.securityAgents) }
#Preview("Overview: Recent Activity") { overviewSectionPreview(.recentActivity) }
#endif
