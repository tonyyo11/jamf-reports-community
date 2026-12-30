import SwiftUI

struct Sidebar: View {
    @Environment(WorkspaceStore.self) private var workspace
    @Binding var activeTab: Tab
    let mode: SidebarMode
    /// Replaces what the workspace and the stored choices decide. Only a preview sets it, for a
    /// workspace kind no demo workspace is (Jamf Protect only).
    var visibilityOverride: TabVisibility?
    /// Per-user tab visibility — backed by `@AppStorage("hiddenTabs")` at the
    /// app root. The Sidebar filters out hidden items and skips groups that
    /// would render empty so the layout never shows orphan headers.
    @AppStorage("hiddenTabs") private var hiddenTabsRaw: String = ""

    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    // Workspace chip affordance: SwiftUI's Menu does not expose its open state, so
    // we approximate "engaged" by combining hover + keyboard focus. Both feed the
    // glow/ring shown around the avatar and chip surface.
    @State private var chipHovered: Bool = false
    @FocusState private var chipFocused: Bool
    @State private var hoveredItem: Tab? = nil
    /// The profile's task and a refresh request both read the badge counts: the later one paints.
    @State private var badgeReads = ReadSequence()
    /// Live badge counts, read off the main actor: `body` re-runs on every hover.
    @State private var liveTrendCount = 0
    @State private var liveReportCount = 0
    /// Newest data-folder mtime per profile, read off the main actor; an absent key is unread.
    @State private var syncedDates: [String: (newest: Date?, refused: Bool)] = [:]

    private var visibility: TabVisibility {
        visibilityOverride ?? workspace.tabVisibility(hiddenRaw: hiddenTabsRaw)
    }

    /// Groups filtered by user visibility. Empty groups are dropped entirely.
    private var visibleGroups: [Tab.NavGroup] {
        let visibility = visibility
        return Tab.navGroups.compactMap { group in
            let visible = group.items.filter { visibility.isVisible($0) }
            guard !visible.isEmpty else { return nil }
            return Tab.NavGroup(id: group.id, label: group.label, items: visible)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // macOS traffic-light spacer (real traffic-lights come from the window
            // chrome when `windowStyle(.hiddenTitleBar)` is removed; keeping this
            // empty band so the sidebar height aligns with the titlebar).
            Color.clear.frame(height: Theme.Metrics.titlebarHeight)

            brandBlock
                .padding(.horizontal, mode == .compact ? 14 : 16)
                .padding(.bottom, 14)

            // Hairlines at both scroll edges, so a row half under the header or
            // the chip reads as scrolled rather than as text running into them.
            ScrollView {
                navStack
                    .background(alignment: .top) {
                        if mode == .compact { compactRailTray }
                    }
            }
            .overlay(alignment: .top) { scrollEdgeHairline }
            .overlay(alignment: .bottom) { scrollEdgeHairline }

            // The compact chip is the 36 pt avatar plus padding, which 12 pt
            // gutters would squeeze in a 64 pt rail.
            workspaceChip
                .padding(.horizontal, mode == .compact ? 8 : 12)
                .padding(.top, 8)
                .padding(.bottom, 12)
        }
        .background(reduceTransparency ? AnyShapeStyle(Theme.Colors.winBG2) : AnyShapeStyle(.regularMaterial))
        .overlay(alignment: .trailing) {
            Rectangle().fill(Theme.Colors.hairline).frame(width: 0.5)
        }
        .task(id: workspace.sidebarLoadKey) {
            await loadBadgeCounts()
        }
        .onReceive(NotificationCenter.default.publisher(for: .refreshActiveTab)) { _ in
            Task { await loadBadgeCounts() }
        }
    }

    private var scrollEdgeHairline: some View {
        Rectangle().fill(Theme.Colors.hairline).frame(height: 0.5)
    }

    @ViewBuilder
    private var navStack: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(visibleGroups) { group in
                navSection(group)
            }
        }
    }

    /// Subtle "tray" behind the icon column in compact mode. Defines the interactive
    /// zone without painting the full 64pt sidebar width.
    @ViewBuilder
    private var compactRailTray: some View {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(Color.white.opacity(0.025))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Theme.Colors.hairline, lineWidth: 0.5)
            )
            .padding(.horizontal, 8)
            .allowsHitTesting(false)
    }

    // MARK: Brand block (org name + app name)

    @ViewBuilder
    private var brandBlock: some View {
        if mode == .compact {
            // Compact: just a tiny dot in PN&P gold so the brand isn't completely
            // gone but doesn't compete with icons.
            HStack {
                Spacer()
                Circle().fill(Theme.Colors.gold).frame(width: 6, height: 6)
                Spacer()
            }
        } else {
            VStack(alignment: .leading, spacing: 1) {
                Text(workspace.org.name.uppercased())
                    .font(Theme.Fonts.mono(10.5, weight: .bold))
                    .tracking(1.4)
                    .foregroundStyle(Theme.Colors.fg)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text("\(ProductName.display) · v\(appVersion)")
                    .font(.caption)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .foregroundStyle(Theme.Text.tertiary(contrast))
            }
        }
    }

    private var appVersion: String {
        AppVersionState.screenVersion
    }

    // MARK: Nav section

    @ViewBuilder
    private func navSection(_ group: Tab.NavGroup) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if mode != .compact {
                Text(group.label)
                    .font(Theme.Fonts.mono(10, weight: .semibold))
                    .tracking(1.2)
                    .foregroundStyle(Theme.Text.tertiary(contrast))
                    .padding(.horizontal, 22)
                    .padding(.top, 8)
                    .padding(.bottom, 4)
                    .accessibilityAddTraits(.isHeader)
            } else {
                Spacer().frame(height: 6)
            }
            ForEach(group.items) { item in
                navItem(item)
            }
        }
        .padding(.bottom, 4)
    }

    // MARK: Single nav item

    @ViewBuilder
    private func navItem(_ item: Tab) -> some View {
        let isActive = activeTab.host == item
        Button {
            activeTab = item
        } label: {
            HStack(spacing: 9) {
                Image(systemName: item.sfSymbol)
                    .font(.system(size: mode == .compact ? 15 : 13, weight: .medium))
                    .foregroundStyle(isActive ? Theme.Colors.gold : Theme.Colors.fgMuted)
                    .frame(width: mode == .compact ? 20 : 16, height: mode == .compact ? 20 : 16)

                if mode != .compact {
                    // One line per row: a legacy scroller takes ~15 pt of the
                    // 232 pt sidebar, which wrapped "Compliance Benchmarks".
                    Text(item.label)
                        .font(.callout)
                        .foregroundStyle(isActive ? Theme.Colors.fg : Theme.Colors.fg2)
                        .lineLimit(1)
                        .minimumScaleFactor(0.9)
                        .allowsTightening(true)
                        .truncationMode(.tail)
                    Spacer(minLength: 4)
                    if let badge = badge(for: item) {
                        Text(badge)
                            .font(Theme.Fonts.mono(10, weight: .semibold))
                            .foregroundStyle(
                                item.badgeIsGold ? Theme.Colors.goldBright : Theme.Colors.fg2)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(
                                Capsule().fill(
                                    item.badgeIsGold ? Theme.Colors.gold.opacity(0.2) : Color.white.opacity(0.08)
                                )
                            )
                    }
                }
            }
            .padding(.horizontal, mode == .compact ? 0 : 10)
            .padding(.vertical, mode == .compact ? 6 : 0)
            .frame(maxWidth: .infinity, alignment: mode == .compact ? .center : .leading)
            .frame(minHeight: mode == .compact ? 0 : 28)
            .background(
                RoundedRectangle(cornerRadius: mode == .compact ? 8 : 6, style: .continuous)
                    .fill(
                        isActive ? Theme.Colors.gold.opacity(0.18) :
                        (hoveredItem == item && !isActive ? Theme.Surface.hover(contrast) : .clear)
                    )
                    .padding(.horizontal, mode == .compact ? 4 : 0)
            )
            .overlay(alignment: .leading) {
                if isActive {
                    Capsule()
                        .fill(Theme.Colors.gold)
                        .frame(width: 3)
                        .padding(.vertical, 6)
                        .padding(.leading, mode == .compact ? 4 : 0)
                }
            }
            .padding(.horizontal, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            hoveredItem = hovering ? item : (hoveredItem == item ? nil : hoveredItem)
        }
        .accessibilityLabel(navAccessibilityLabel(for: item))
        .accessibilityHint(navAccessibilityHint(for: item))
        .accessibilityAddTraits(isActive ? .isSelected : [])
        .help(item.label)
    }

    private func navAccessibilityLabel(for item: Tab) -> String {
        guard let badge = badge(for: item) else { return item.label }
        return "\(item.label), \(badge)"
    }

    /// A host row names how many sections it opens ("3 sections"); a plain row says nothing.
    private func navAccessibilityHint(for item: Tab) -> String {
        guard !item.parts.isEmpty else { return "" }
        let visibility = visibility
        let count = item.parts.filter { visibility.isVisible($0) }.count
        return count == 1 ? L("\(count) section") : L("\(count) sections")
    }

    /// Counts what the tab lists. Demo mode counts the demo's own data (its
    /// profiles and schedules already come through the store) and never reads
    /// a folder, since the demo profile's name could match a real workspace.
    private func badge(for item: Tab) -> String? {
        Self.badgeText(
            for: item,
            trends: workspace.demoMode ? DemoData.trendDates.count : liveTrendCount,
            reports: workspace.demoMode ? DemoData.generatedReports.count : liveReportCount,
            schedules: workspace.schedules.count, visibility: visibility,
            schedulesUnreadable: workspace.handBuiltUnreadable != nil)
    }

    /// The Generated count sits on the Report History row, the trend count on Trends and the
    /// schedule count on Automation; no other row carries one. The Generated count shows only
    /// while the Generated part is visible, since it counts what that part lists.
    nonisolated static func badgeText(
        for item: Tab, trends: Int, reports: Int, schedules: Int, visibility: TabVisibility,
        schedulesUnreadable: Bool
    ) -> String? {
        let count: Int
        switch item {
        case .trends: count = trends
        case .reportHistory: count = visibility.isVisible(.reports) ? reports : 0
        // With the hand-built list unreadable the listed count is the managed part only.
        case .schedules: count = schedulesUnreadable ? 0 : schedules
        default: return nil
        }
        return count > 0 ? "\(count)" : nil
    }

    /// Reads the stored date; the timeline re-renders it each minute, so "5m ago" ticks.
    @ViewBuilder
    private var syncLabel: some View {
        if workspace.demoMode {
            // The demo was last synced by its Daily Snapshot Collection run.
            syncText(L("Synced Apr 25, 06:01"))
        } else if let sync = syncedDates[workspace.profile] {
            TimelineView(.everyMinute) { context in
                syncText(WorkspaceStore.syncLabel(
                    newest: sync.newest, refused: sync.refused, now: context.date))
            }
        }
    }

    private func syncText(_ text: String) -> some View {
        Text(text)
            .font(Theme.Fonts.mono(10))
            .tracking(0.4)
            .foregroundStyle(Theme.Text.secondary)
    }

    private func loadBadgeCounts() async {
        let profile = workspace.profile
        let ticket = badgeReads.begin()
        guard !workspace.demoMode else { return }
        await workspace.refreshDeviceCounts()
        let counts = await Self.readBadgeCounts(profile: profile)
        guard !Task.isCancelled, profile == workspace.profile, badgeReads.isLatest(ticket)
        else { return }
        liveTrendCount = counts.trends
        liveReportCount = counts.reports
        // After the badges, so the folder scan never delays them.
        let sync = await Task.detached(priority: .utility) {
            WorkspaceStore.lastSync(profile: profile)
        }.value
        if !Task.isCancelled, badgeReads.isLatest(ticket) { syncedDates[profile] = sync }
    }

    private nonisolated static func readBadgeCounts(
        profile: String
    ) async -> (trends: Int, reports: Int) {
        let trends = (try? WorkspacePaths.summariesDir(for: profile))
            .map { SummaryJSONParser.parseDirectory($0).count } ?? 0
        return (trends, ReportLibrary().stats(profile: profile).count)
    }

    // MARK: Workspace switcher chip (bottom of sidebar)

    @ViewBuilder
    private var workspaceChip: some View {
        let engaged = chipHovered || chipFocused
        Menu {
            workspaceMenuItems
            Divider()
            Button("Add workspace or product…") {
                NotificationCenter.default.post(name: .showAddSheet, object: nil)
            }
        } label: {
            HStack(spacing: 10) {
                let activeProfile = workspace.profiles.first(where: { $0.name == workspace.profile })
                workspaceAvatar(engaged: engaged)
                    .frame(width: 36, height: 22)
                    .overlay(alignment: .topTrailing) {
                        if activeProfile?.status == .error {
                            // The chip's own label names the error state.
                            StatusMark(tone: .danger)
                                .offset(x: 2, y: -2)
                        }
                    }

                if mode != .compact {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(workspace.profile)
                            .font(Theme.Fonts.mono(12, weight: .semibold))
                            .foregroundStyle(Theme.Colors.fg)
                            .lineLimit(1)
                        syncLabel
                    }
                    Spacer()
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 10))
                        .foregroundStyle(Theme.Colors.fgMuted)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, mode == .compact ? 6 : 10)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(engaged ? Theme.Surface.interactive(contrast) : Theme.Surface.high(contrast).opacity(0.5))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(
                                engaged ? Theme.Colors.gold.opacity(0.45) : Theme.Colors.hairlineStrong,
                                lineWidth: engaged ? 0.75 : 0.5
                            )
                    )
                    .shadow(
                        color: engaged ? Theme.Colors.gold.opacity(0.22) : .clear,
                        radius: engaged ? 8 : 0
                    )
            )
        }
        // `.borderlessButton` flattens the label to its first image and text,
        // which drew a bare chevron and monogram; `.button` with a plain style
        // draws the whole chip, as the Data Sources scope pill does.
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .focused($chipFocused)
        .onHover { chipHovered = $0 }
        .motionSafeAnimation(.easeOut(duration: 0.18), value: engaged)
        .accessibilityLabel(Self.workspaceChipLabel(
            profile: workspace.profile, subtitle: workspaceSubtitle,
            hasError: workspace.profiles.first { $0.name == workspace.profile }?.status == .error))
        .accessibilityHint("Activate to switch workspace")
    }

    /// Spoken name of the workspace chip; the red dot on the avatar is `hasError`.
    static func workspaceChipLabel(profile: String, subtitle: String, hasError: Bool) -> String {
        (hasError ? L("Workspace: \(profile). \(subtitle). Has an error.") : L("Workspace: \(profile). \(subtitle)."))
    }

    /// Profiles that belong to a connection sit under a section titled with its name and show
    /// the member's label; the rest list as before, after the sections.
    @ViewBuilder
    private var workspaceMenuItems: some View {
        let grouping = workspace.connectionGrouping
        ForEach(grouping.sections) { section in
            Section(section.connection.name) {
                ForEach(section.entries) { entry in
                    workspaceMenuButton(entry.profile, title: entry.label)
                }
            }
        }
        ForEach(grouping.ungrouped) { profile in
            workspaceMenuButton(profile, title: profile.name)
        }
    }

    private func workspaceMenuButton(_ p: JamfCLIProfile, title: String) -> some View {
        Toggle(isOn: Binding(
            get: { p.name == workspace.profile },
            set: { _ in workspace.setProfile(p.name) })
        ) {
            let count = workspace.deviceCount(for: p.name)
            HStack {
                Text(title)
                if let count, count > 0 {
                    Text(count == 1 ? L("· 1 device") : L("· \(count) devices")).foregroundStyle(.secondary)
                }
            }
        }
    }

    /// Subtitle under the workspace name. Shows the initialized-workspace count when
    /// it's informative (>0); otherwise falls back to the static label.
    private var workspaceSubtitle: String {
        let count = workspace.initializedProfiles.count
        guard count > 0 else { return L("Active workspace") }
        return (count == 1 ? L("\(count) workspace") : L("\(count) workspaces"))
    }

    /// The first four characters, without a trailing separator: "nfr-pro" reads "NFR", not "NFR-".
    nonisolated static func monogram(_ profile: String) -> String {
        String(profile.prefix(4)).trimmingCharacters(in: CharacterSet(charactersIn: "-_. "))
            .uppercased()
    }

    /// Distinctive avatar: gradient derived from a hue keyed off the profile's first
    /// letter, so each workspace gets a stable but unique tint. Adds a gold ring when
    /// the chip is engaged. The monogram shows the first four characters of the
    /// profile slug so adjacent workspaces (e.g. "prod" / "prod-dr") stay tellable
    /// apart at a glance.
    @ViewBuilder
    private func workspaceAvatar(engaged: Bool) -> some View {
        let monogram = Self.monogram(workspace.profile)
        let hue = avatarHue(for: workspace.profile)
        ZStack {
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(LinearGradient(
                    colors: [
                        Color(hue: hue, saturation: 0.55, brightness: 0.55),
                        Color(hue: hue, saturation: 0.70, brightness: 0.38),
                    ],
                    startPoint: .topLeading, endPoint: .bottomTrailing
                ))
            Text(monogram)
                .font(Theme.Fonts.mono(10, weight: .bold))
                .foregroundStyle(.white)
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .strokeBorder(
                    engaged ? Theme.Colors.goldBright.opacity(0.85) : Color.white.opacity(0.10),
                    lineWidth: engaged ? 1.2 : 0.5
                )
        }
        .accessibilityLabel("Workspace \(monogram)")
    }

    /// Stable hue in [0,1) derived from the profile name, so the same workspace
    /// always renders with the same gradient.
    private func avatarHue(for name: String) -> Double {
        guard let first = name.unicodeScalars.first else { return 0.12 }
        // Spread adjacent letters in the alphabet using multiplication factor, avoid gold band (~0.10–0.18)
        let base = Double((first.value &* 47) % 360) / 360.0
        return ((base + 0.30).truncatingRemainder(dividingBy: 1.0))
    }
}

extension WorkspaceStore {
    /// What restarts the sidebar's reads: the badge counts and the "Synced" line. A collect or
    /// generate run flips the in-flight flag when it starts and ends. The completed count takes
    /// in every workspace's collects and the background runs seen ending, since the menu shows
    /// each one's device count.
    var sidebarLoadKey: String {
        "\(profile)|\(demoMode)|\(isCollectInFlight(for: profile))|"
            + "\(completedCollects.values.reduce(0, +))|"
            + profiles.map(\.name).joined(separator: ",")
    }
}

#if DEBUG
// The footer version reads the app bundle, which a preview process does not carry the beta
// stamp of, so the beta form is not shown here (`AppVersionState.displayVersion` has its tests).
#Preview("Sidebar") { sidebarPreview(.expanded, width: Theme.Metrics.sidebarWidthExpanded) }

#Preview("Sidebar, compact") { sidebarPreview(.compact, width: Theme.Metrics.sidebarWidthCompact) }

#Preview("Sidebar, Jamf School") {
    sidebarPreview(.expanded, width: Theme.Metrics.sidebarWidthExpanded, profile: "meridianedu")
}

#Preview("Sidebar, schedule list unreadable") {
    sidebarPreview(
        .expanded, width: Theme.Metrics.sidebarWidthExpanded, scheduleListUnreadable: true)
}

#Preview("Sidebar, Jamf Protect only") {
    sidebarPreview(
        .expanded, width: Theme.Metrics.sidebarWidthExpanded,
        visibility: TabVisibility().limited(to: EnvironmentProducts(
            products: [.protect], composition: .unknown)))
}

@MainActor
private func sidebarPreview(
    _ mode: SidebarMode, width: CGFloat, profile: String? = nil,
    visibility: TabVisibility? = nil, scheduleListUnreadable: Bool = false
) -> some View {
    let workspace = scheduleListUnreadable
        ? unreadableScheduleListPreviewWorkspace() : WorkspaceStore(demoMode: true)
    if let profile { workspace.setProfile(profile) }
    return Sidebar(activeTab: .constant(.overview), mode: mode, visibilityOverride: visibility)
        .environment(workspace)
        .frame(width: width, height: 800)
        .background(Theme.Colors.winBG)
        .preferredColorScheme(.dark)
}
#endif
