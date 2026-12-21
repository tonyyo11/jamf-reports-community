import SwiftUI

/// Group inventory dashboard for Classic API computer groups, mobile device groups,
/// and advanced mobile device searches. Surfaces group counts, member counts, empty and
/// unused groups, and each search's criteria from snapshots the app already collects.
struct GroupsView: View {
    @Environment(WorkspaceStore.self) private var workspace
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var snapshot: GroupInventoryService.Snapshot = .empty
    /// The `dataSource` `snapshot` was read for; the content waits for it to match.
    @State private var loadedSource: String?
    @State private var reloads = 0
    /// The caption: these figures count every device whatever the unmanaged switch says.
    @State private var wholeFleetNote: FleetScopeNote?
    /// The searches table's sort, kept per Mac as `<column>:asc|desc` (`TableSort`); "" is unsorted.
    @AppStorage("tableSort.groups.searches") private var searchesSortRaw = ""
    /// What demo mode shows; a preview passes another to draw a state demo data lacks.
    private let demoSnapshot: GroupInventoryService.Snapshot

    init(demoSnapshot: GroupInventoryService.Snapshot = DemoData.groupInventory) {
        self.demoSnapshot = demoSnapshot
    }

    var body: some View {
        PageScaffold {
            PageHeader(
                kicker: L("Fleet"),
                title: L("Groups & Searches"),
                subtitle: subtitle,
                // The demo dataset is frozen on purpose; an age warning on it is noise.
                lastModified: workspace.demoMode ? nil : snapshot.snapshotDate
            )
            ScopeFootnote(note: wholeFleetNote)

            if loadedSource != dataSource {
                ScreenLoadingCard(what: L("groups"))
            } else if let failure = snapshot.loadError, !snapshot.isDetected {
                ReadFailureCard(
                    title: L("Couldn't read group data"),
                    text: GroupInventoryService.text(for: failure),
                    remedy: failure.remedyTab) { reloads += 1 }
            } else {
                // Shared StaleDataBanner surfaces snapshot freshness above the main content.
                // Suppressed in demo mode (the demo dataset is intentionally static and
                // not user-perceivably "stale"). Renders nothing when source is .fresh.
                if !workspace.demoMode {
                    CollectNowBanner(source: snapshot.cacheSource, tiers: [.inventory])
                }

                if let failure = snapshot.loadError {
                    PartialReadBanner(
                        text: GroupInventoryService.text(for: failure), retry: { reloads += 1 })
                }
                if !snapshot.isDetected {
                    emptyState
                } else {
                    summaryTiles
                    // A list that could not be read is left out: "No computer groups found."
                    // would be false.
                    if !unread("classic-computer-groups") {
                        GroupTableCard(
                            title: L("Computer Groups"), emptyText: L("No computer groups found."),
                            groups: snapshot.classicComputerGroups, platform: .computer,
                            snapshot: snapshot)
                    }
                    if !unread("classic-mobile-device-groups") {
                        GroupTableCard(
                            title: L("Mobile Device Groups"),
                            emptyText: L("No mobile device groups found."),
                            groups: snapshot.classicMobileGroups, platform: .mobile,
                            snapshot: snapshot)
                    }
                    if !snapshot.advancedMobileSearches.isEmpty {
                        advancedSearchesCard
                    }
                }
            }
        }
        .tint(Theme.Colors.goldBright)
        .task(id: "\(dataSource)|\(reloads)") { await load() }
        .wholeFleetCaption(note: $wholeFleetNote)
        .onReceive(NotificationCenter.default.publisher(for: .refreshActiveTab)) { _ in
            reloads += 1
        }
    }

    private var subtitle: String? {
        // Counts of the halves that read would be read as the whole.
        guard snapshot.loadError == nil else { return nil }
        let totalGroups = snapshot.classicComputerGroupCount + snapshot.classicMobileGroupCount
        let totalSearches = snapshot.advancedSearchCount

        if totalGroups > 0 && totalSearches > 0 {
            let groups = totalGroups == 1 ? L("\(totalGroups) group") : L("\(totalGroups) groups")
            let searches = totalSearches == 1 ? L("\(totalSearches) search") : L("\(totalSearches) searches")
            return L("\(groups) and \(searches).")
        } else if totalGroups > 0 {
            return (totalGroups == 1 ? L("\(totalGroups) group tracked across computer and mobile platforms.") : L("\(totalGroups) groups tracked across computer and mobile platforms."))
        } else if totalSearches > 0 {
            return (totalSearches == 1 ? L("\(totalSearches) advanced mobile search.") : L("\(totalSearches) advanced mobile searches."))
        } else {
            return nil
        }
    }

    // MARK: - Data loading

    /// Changes when the profile does, and when demo mode flips under the same profile name.
    private var dataSource: String { "\(workspace.demoMode)|\(workspace.profile)" }

    /// Decodes off the main thread; the task is cancelled when `dataSource` or `reloads` changes.
    private func load() async {
        let source = dataSource
        if loadedSource != source { loadedSource = nil; snapshot = .empty }
        // The demo profile's name could match a real workspace on this Mac;
        // demo mode never reads one.
        guard !workspace.demoMode else {
            snapshot = demoSnapshot
            loadedSource = source
            return
        }
        let profile = workspace.profile
        guard let loaded = await ScreenLoad.paint(
            stillCurrent: { source == dataSource },
            read: { GroupInventoryService.load(profile: profile) }
        ) else { return }
        snapshot = loaded
        loadedSource = source
    }

    /// Maps Jamf's siteId to a display label, matching the Python sheet convention:
    /// `-1` and empty / nil both represent "All Sites" (no site restriction).
    nonisolated static func siteLabel(_ siteId: String?) -> String {
        switch siteId {
        case nil, "", "-1": return L("All Sites")
        case let id?: return id
        }
    }

    // MARK: - Views

    private var emptyState: some View {
        Card(padding: 24) {
            EmptyStateView(
                systemImage: "rectangle.3.group",
                title: L("No group data detected"),
                message: L("Collect data for this screen with the Collect now banner when it shows, or run this command."),
                commands: [EmptyStateView.collectCommand(
                    profile: workspace.profile, kinds: [
                        "classic-computer-groups", "classic-mobile-device-groups",
                        "advanced-mobile-device-searches",
                    ])],
                primaryAction: workspace.collectEmptyAction(tiers: [.inventory])
            )
        }
    }

    private var summaryTiles: some View {
        VStack(alignment: .leading, spacing: 12) {
            EqualHeightTileGrid(minTileWidth: 200) {
                StatTile(
                    label: L("Computer Groups"),
                    value: unread("classic-computer-groups")
                        ? "—" : "\(snapshot.classicComputerGroupCount)",
                    sub: unread("classic-computer-groups")
                        ? L("Could not be read")
                        : L("\(snapshot.classicComputerSmartGroupCount) smart, \(snapshot.classicComputerStaticGroupCount) static"),
                    fillsHeight: true)
                StatTile(
                    label: L("Mobile Device Groups"),
                    value: unread("classic-mobile-device-groups")
                        ? "—" : "\(snapshot.classicMobileGroupCount)",
                    sub: unread("classic-mobile-device-groups")
                        ? L("Could not be read")
                        : L("\(snapshot.classicMobileSmartGroupCount) smart, \(snapshot.classicMobileStaticGroupCount) static"),
                    fillsHeight: true)
                StatTile(
                    label: L("Empty Groups"),
                    value: snapshot.emptyGroupCount.map(String.init) ?? "—",
                    sub: snapshot.emptyGroupCount != nil ? L("No members")
                        : unreadGroupList ? L("Could not be read")
                        : L("Member counts not collected yet"),
                    fillsHeight: true)
                StatTile(
                    label: L("Unused Groups"),
                    value: snapshot.unusedGroupCount.map(String.init) ?? "—",
                    sub: unusedCaption,
                    fillsHeight: true)
                StatTile(
                    label: L("Policies With No Scope"),
                    value: snapshot.unscopedPolicyCount.map(String.init) ?? "—",
                    sub: snapshot.unscopedPolicyCount == nil
                        ? (unread("policy-status")
                            ? L("Could not be read") : L("Policy status not collected yet"))
                        : L("Target no computers"),
                    fillsHeight: true)
            }
            tileActions
        }
    }

    /// The kind's file did not read, so its figure shows a dash and its card is left out
    /// instead of claiming there are none. A kind that read as empty is not unread.
    private func unread(_ kind: String) -> Bool { snapshot.unreadableKinds.contains(kind) }

    /// A member count would leave out a group list, or the member counts, that did not read.
    private var unreadGroupList: Bool {
        snapshot.unreadableKinds.contains(
            where: GroupInventoryService.Snapshot.groupListKinds.contains)
    }

    private var unusedCaption: String {
        if unread("classic-computer-groups") { return L("Could not be read") }
        guard let date = snapshot.analysisDate else {
            return L("Run Analyze Groups in Health Audit")
        }
        return Self.unusedCaption(analyzed: date, now: now, staleDays: staleDays)
    }

    private var now: Date { workspace.demoMode ? DemoData.referenceDate : Date() }
    private var staleDays: Int { workspace.configState.staleRule.days }

    /// The analysis behind the count and the UNUSED tags is older than the stale rule allows.
    private var analysisIsOld: Bool {
        snapshot.analysisDate.map { Self.analysisAge($0, now: now) > staleDays } ?? false
    }

    nonisolated static func analysisAge(_ date: Date, now: Date) -> Int {
        max(Calendar.current.dateComponents([.day], from: date, to: now).day ?? 0, 0)
    }

    /// An analysis older than the stale rule's days says how old it is, so its count and the
    /// UNUSED tags are not read as current.
    nonisolated static func unusedCaption(analyzed date: Date, now: Date, staleDays: Int) -> String {
        let age = analysisAge(date, now: now)
        guard age <= staleDays else {
            return L("From an analysis \(age) days old; run Analyze Groups again")
        }
        let day = date.formatted(date: .abbreviated, time: .omitted)
        return L("Computer groups no policy or profile uses, from Health Audit, \(day)")
    }

    @ViewBuilder
    private var tileActions: some View {
        HStack(spacing: 8) {
            if snapshot.analysisDate == nil || analysisIsOld {
                PNPButton(title: L("Open Health Audit"), icon: "arrow.right", size: .sm) {
                    open(.audit)
                }
                .help("Analyze Groups on the Health Audit screen finds unused groups.")
            }
            if (snapshot.unscopedPolicyCount ?? 0) > 0 {
                PNPButton(title: L("Review policies with no scope"), icon: "arrow.right", size: .sm) {
                    open(.policyProfile)
                }
            }
        }
    }

    private func open(_ tab: Tab) {
        NotificationCenter.default.post(
            name: .navigateToTab, object: nil, userInfo: ["tab": tab.rawValue])
    }

    private var searchesSort: Binding<[TableSort<SearchRowWrapper>]> {
        TableSort.binding(raw: $searchesSortRaw, default: nil, columns: Self.searchColumns)
    }

    /// The wrappers are built, then sorted, so each row keeps its `index` id.
    private var sortedSearches: [SearchRowWrapper] {
        AppLogger.signpost("table-sort") {
            Self.sortedSearches(
                snapshot.advancedMobileSearches, by: searchesSort.wrappedValue.first)
        }
    }

    nonisolated static func sortedSearches(
        _ searches: [AdvancedMobileSearchRow], by sort: TableSort<SearchRowWrapper>?
    ) -> [SearchRowWrapper] {
        let wrapped = searches.enumerated()
            .map { SearchRowWrapper(search: $0.element, index: $0.offset) }
        return TableSort.sorted(wrapped, by: sort) { searchSortValue($0.search, $1) }
    }

    /// One table row per group, built before any sort so each keeps its `index` id.
    nonisolated static func groupRows(
        _ groups: [ClassicGroupRow], snapshot: GroupInventoryService.Snapshot,
        platform: GroupInventoryService.Platform
    ) -> [GroupRowWrapper] {
        groups.enumerated().map { offset, group in
            GroupRowWrapper(
                group: group, detail: snapshot.detail(for: group, platform), index: offset)
        }
    }

    private func searchToken(
        _ column: SearchColumn, order: SortOrder = .forward
    ) -> TableSort<SearchRowWrapper> {
        TableSort(column: column.rawValue, order: order)
    }

    private var advancedSearchesCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                SectionHeader(
                    title: L("Advanced Mobile Searches"),
                    trailing: (snapshot.advancedSearchCount == 1 ? L("\(snapshot.advancedSearchCount) search") : L("\(snapshot.advancedSearchCount) searches"))
                )

                // Headers keep room for the sort chevron beside their title.
                let displayFields = PageTableMetrics.headerFit(
                    L("Display Fields"), min: 80, ideal: 80, sortable: true)
                let site = PageTableMetrics.headerFit(L("Site"), min: 60, ideal: 60, sortable: true)
                Table(sortedSearches, sortOrder: searchesSort) {
                    TableColumn("Name", sortUsing: searchToken(.name)) { wrapper in
                        let name = Self.searchNameText(wrapper.search)
                        Text(name)
                            .font(.callout.weight(.medium))
                            .foregroundStyle(Theme.Colors.fg)
                            .tableCellText(name)
                    }
                    .width(min: 160, ideal: 160)

                    TableColumn("Criteria", sortUsing: searchToken(.criteria)) { wrapper in
                        let text = wrapper.search.criteriaSummary
                        Text(text)
                            .font(.callout)
                            .foregroundStyle(Theme.Text.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .tableCellText(text)
                    }
                    .width(min: 260, ideal: 260)

                    TableColumn(
                        "Display Fields", sortUsing: searchToken(.displayFields, order: .reverse)
                    ) { wrapper in
                        let fields = Self.displayFieldsText(wrapper.search.displayFields)
                        Text(fields)
                            .font(.caption)
                            .foregroundStyle(Theme.Text.tertiary(contrast))
                            .tableCellText(fields)
                    }
                    .width(min: displayFields.min, ideal: displayFields.ideal)

                    TableColumn("Site", sortUsing: searchToken(.site)) { wrapper in
                        let label = Self.siteLabel(wrapper.search.siteId)
                        Text(label)
                            .font(Theme.Fonts.mono(11))
                            .foregroundStyle(Theme.Text.tertiary(contrast))
                            .tableCellText(label)
                    }
                    .width(min: site.min, ideal: site.ideal)
                }
                .pageTableHeight(
                    rows: snapshot.advancedSearchCount,
                    columns: [160, 260, displayFields.ideal, site.ideal])
                .font(.callout)
            }
        }
    }
}

/// The sortable columns of the group and search tables and the value each sorts by. Column ids
/// are fixed English ids: they are also stored (`TableSort.stored`), so a title never stands in.
extension GroupsView {
    enum GroupColumn: String, CaseIterable { case name, type, status, members, description, id }
    enum SearchColumn: String, CaseIterable { case name, criteria, displayFields, site }

    /// How many fields a search lists, or a dash where jamf-cli gave no list (not 0).
    nonisolated static func displayFieldsText(_ fields: [String]?) -> String {
        fields.map { String($0.count) } ?? "—"
    }

    static let groupColumns = GroupColumn.allCases.map(\.rawValue)
    static let searchColumns = SearchColumn.allCases.map(\.rawValue)

    /// A name that is there: nil and "" are both none. The Name cell then says "Untitled Group"
    /// or "Untitled Search" and its sort treats the row as absent, so one rule decides both.
    nonisolated static func presentName(_ name: String?) -> String? {
        name.flatMap { $0.isEmpty ? nil : $0 }
    }

    nonisolated static func groupNameText(_ group: ClassicGroupRow) -> String {
        presentName(group.name) ?? L("Untitled Group")
    }

    nonisolated static func searchNameText(_ search: AdvancedMobileSearchRow) -> String {
        presentName(search.name) ?? L("Untitled Search")
    }

    /// What the Type cell shows and the column sorts by.
    nonisolated static func typeLabel(_ group: ClassicGroupRow) -> String {
        group.isSmart ? L("Smart") : L("Static")
    }

    /// A group with no member count (the groups snapshot was not collected) is absent in Members,
    /// as its cell shows a dash. Status sorts as it reads: Empty, then Unused; blank is absent.
    nonisolated static func groupSortValue(
        _ group: ClassicGroupRow, _ detail: GroupInventoryService.GroupDetail, _ column: String
    ) -> SortValue? {
        switch GroupColumn(rawValue: column) {
        case .name: presentName(group.name).map { .text($0) }
        case .type: SortValue.nonEmpty(typeLabel(group))
        case .status: statusRank(detail)
        case .members: detail.memberCount.map { .number(Double($0)) }
        case .description: SortValue.nonEmpty(detail.description)
        case .id: group.id.map { .number(Double($0)) }
        case nil: nil
        }
    }

    /// Empty counts 2 and Unused 1; a group that is neither has a blank cell, so it is absent.
    nonisolated private static func statusRank(
        _ detail: GroupInventoryService.GroupDetail
    ) -> SortValue? {
        let rank = (detail.isEmpty ? 2 : 0) + (detail.unused == true ? 1 : 0)
        return rank == 0 ? nil : .number(Double(rank))
    }

    /// A search without a display-field list is absent, not a list of none.
    nonisolated static func searchSortValue(
        _ search: AdvancedMobileSearchRow, _ column: String
    ) -> SortValue? {
        switch SearchColumn(rawValue: column) {
        case .name: presentName(search.name).map { .text($0) }
        case .criteria: SortValue.nonEmpty(search.criteriaSummary)
        case .displayFields: search.displayFields.map { .number(Double($0.count)) }
        case .site: SortValue.nonEmpty(siteLabel(search.siteId))
        case nil: nil
        }
    }

    /// The Status column: 120, or its Empty and Unused pills side by side with their 4 pt gap
    /// (Brazilian "VAZIO" and "NÃO UTILIZADO"). Only Empty is a status tone with a glyph.
    nonisolated static func statusWidth(
        empty: String = L("Empty"), unused: String = L("Unused"), differentiate: Bool
    ) -> CGFloat {
        max(120, PageTableMetrics.pillWidth([empty], glyph: differentiate) + 4
            + PageTableMetrics.pillWidth([unused]))
    }
}

// MARK: - Group table

/// One platform's group table, with member counts and Empty / Unused flags.
private struct GroupTableCard: View {
    @Environment(WorkspaceStore.self) private var workspace
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiate
    let title: String
    let emptyText: String
    let groups: [ClassicGroupRow]
    let platform: GroupInventoryService.Platform
    let snapshot: GroupInventoryService.Snapshot
    /// This platform's sort, kept per Mac as `<column>:asc|desc` (`TableSort`); "" is unsorted.
    @AppStorage private var sortRaw: String

    init(
        title: String, emptyText: String, groups: [ClassicGroupRow],
        platform: GroupInventoryService.Platform, snapshot: GroupInventoryService.Snapshot
    ) {
        (self.title, self.emptyText, self.groups) = (title, emptyText, groups)
        (self.platform, self.snapshot) = (platform, snapshot)
        _sortRaw = AppStorage(
            wrappedValue: "", "tableSort.groups.\(platform == .computer ? "computer" : "mobile")")
    }

    private var sort: Binding<[TableSort<GroupRowWrapper>]> {
        TableSort.binding(raw: $sortRaw, default: nil, columns: GroupsView.groupColumns)
    }

    /// A site's list of groups can run to thousands, so it sorts off the main actor and the table
    /// shows the rows as they come until that lands (`SortedRows`).
    @State private var sortedRows = SortedRows<GroupRowWrapper>()

    private var sortStored: String { sort.wrappedValue.first?.stored ?? "" }

    /// What the sorted rows were, or are to be, built from: either changing re-sorts.
    private struct SortInput: Equatable {
        let rows: [GroupRowWrapper]
        let stored: String
    }

    private func resort(_ input: SortInput) async {
        guard let built = await SortedRows.built(
            source: input.rows, by: sort.wrappedValue.first, value: Self.sortValue)
        else { return }
        sortedRows = built
    }

    nonisolated private static func sortValue(
        _ wrapper: GroupRowWrapper, _ column: String
    ) -> SortValue? {
        GroupsView.groupSortValue(wrapper.group, wrapper.detail, column)
    }

    /// The first click sorts in `order`: a count opens largest first.
    private func token(
        _ column: GroupsView.GroupColumn, order: SortOrder = .forward
    ) -> TableSort<GroupRowWrapper> {
        TableSort(column: column.rawValue, order: order)
    }

    var body: some View {
        let source = GroupsView.groupRows(groups, snapshot: snapshot, platform: platform)
        let visible = sortedRows.shown(for: source, sort: sortStored)
        Card {
            VStack(alignment: .leading, spacing: 12) {
                SectionHeader(
                    title: title, trailing: groups.isEmpty ? nil : L("\(groups.count) total"))
                if groups.isEmpty {
                    Text(emptyText)
                        .font(.footnote)
                        .foregroundStyle(Theme.Text.tertiary(contrast))
                        .padding(.bottom, 8)
                } else {
                    table(visible)
                }
            }
        }
        .task(id: SortInput(rows: source, stored: sortStored)) {
            await resort(SortInput(rows: source, stored: sortStored))
        }
    }

    private func table(_ visible: [GroupRowWrapper]) -> some View {
        // Type and Status hold their widest pills (Spanish "INTELIGENTE"); Status can show
        // Empty and Unused side by side.
        let type = PageTableMetrics.pillColumn(
            [L("Smart"), L("Static")], floor: 70, title: L("Type"), glyph: differentiate,
            sortable: true)
        let status = GroupsView.statusWidth(differentiate: differentiate)
        // Headers keep room for the sort chevron beside their title.
        let members = PageTableMetrics.headerFit(L("Members"), min: 60, ideal: 60, sortable: true)
        let description = PageTableMetrics.headerFit(
            L("Description"), min: 84, ideal: 84, sortable: true)
        let id = PageTableMetrics.headerFit(L("ID"), min: 46, ideal: 46, sortable: true)
        return Table(visible, sortOrder: sort) {
            TableColumn("Name", sortUsing: token(.name)) { wrapper in
                let name = GroupsView.groupNameText(wrapper.group)
                Text(name)
                    .font(.callout.weight(.medium))
                    .foregroundStyle(Theme.Colors.fg)
                    .tableCellText(name, whole: GroupsView.presentName(wrapper.group.name) ?? "")
            }
            // Names carry a prefix and a long tail ("… CIS Level 1 (monitor only) – Sequoia"),
            // so the name gets the width a mostly empty Description had.
            .width(min: 160, ideal: 290)

            TableColumn("Type", sortUsing: token(.type)) { wrapper in
                Pill(
                    text: GroupsView.typeLabel(wrapper.group),
                    tone: wrapper.group.isSmart ? .teal : .muted
                )
                .accessibilityLabel("\(GroupsView.typeLabel(wrapper.group)) group")
            }
            .width(min: type, ideal: type)

            TableColumn("Status", sortUsing: token(.status, order: .reverse)) { wrapper in
                HStack(spacing: 4) {
                    if wrapper.detail.isEmpty { Pill(text: L("Empty"), tone: .warn) }
                    if wrapper.detail.unused == true { Pill(text: L("Unused"), tone: .gold) }
                }
            }
            .width(min: status, ideal: status)

            TableColumn("Members", sortUsing: token(.members, order: .reverse)) { wrapper in
                let members = wrapper.detail.memberCount.map(String.init) ?? "—"
                Text(members)
                    .countHelp(.groupMembers, shown: members)
                    .font(.callout)
                    .monospacedDigit()
                    .foregroundStyle(Theme.Text.secondary)
                    .spokenDash(members)
            }
            .width(min: members.min, ideal: members.ideal)

            TableColumn("Description", sortUsing: token(.description)) { wrapper in
                let text = wrapper.detail.description ?? ""
                let shown = text.isEmpty ? "—" : text
                Text(shown)
                    .font(.callout)
                    .foregroundStyle(Theme.Text.tertiary(contrast))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .tableCellText(shown, nothing: wrapper.detail.memberCount != nil)
            }
            .width(min: description.min, ideal: description.ideal)

            TableColumn("ID", sortUsing: token(.id)) { wrapper in
                let id = wrapper.group.id.map(String.init) ?? "—"
                Text(id)
                    .font(Theme.Fonts.mono(11))
                    .foregroundStyle(Theme.Text.tertiary(contrast))
                    .spokenDash(id)
            }
            .width(min: id.min, ideal: id.ideal)
        }
        .contextMenu(forSelectionType: String.self) { ids in
            if let wrapper = visible.first(where: { $0.id == ids.first }) {
                if let name = wrapper.group.name {
                    Button(L("Copy Group Name")) { SystemActions.copyToClipboard(name) }
                }
                // Only computer groups have a console link helper.
                if platform == .computer, let id = wrapper.group.id {
                    OpenInJamfProItem(url: workspace.consoleURL(
                        forComputerGroupID: id, isStatic: !wrapper.group.isSmart))
                }
            }
        }
        .font(.callout)
        .pageTableHeight(
            rows: visible.count, rowHeight: PageTableMetrics.richRowHeight,
            columns: [290, type, status, members.ideal, description.ideal, id.ideal])
    }
}

// MARK: - Table wrappers

/// Wrapper to make ClassicGroupRow identifiable for Table
struct GroupRowWrapper: Identifiable, Equatable, Sendable {
    let group: ClassicGroupRow
    let detail: GroupInventoryService.GroupDetail
    let index: Int

    var id: String {
        if let groupId = group.id {
            return "group_\(groupId)"
        } else {
            return "group_index_\(index)"
        }
    }
}

/// Wrapper to make AdvancedMobileSearchRow identifiable for Table
struct SearchRowWrapper: Identifiable, Sendable {
    let search: AdvancedMobileSearchRow
    let index: Int

    var id: String {
        if let searchId = search.id {
            return "search_\(searchId)"
        } else {
            return "search_index_\(index)"
        }
    }
}
#if DEBUG
#Preview("Groups & Searches") { sortedPagePreview(GroupsView(), sorts: [:], height: 2_000) }

/// The computer group file is damaged and the rest reads: a note above says so, the Computer
/// Groups, Empty Groups and Unused Groups tiles show a dash and the computer card is left out,
/// and the header counts nothing.
#Preview("Groups & Searches: computer group file unreadable") {
    let demo = DemoData.groupInventory
    var partial = GroupInventoryService.Snapshot(
        advancedMobileSearches: demo.advancedMobileSearches, classicComputerGroups: [],
        classicMobileGroups: demo.classicMobileGroups, decodedAnySource: true,
        sourceFile: demo.sourceFile, snapshotDate: demo.snapshotDate)
    partial.loadError = .damaged("classic-computer-groups_2026-12-20.json")
    partial.unreadableKinds = ["classic-computer-groups"]
    return sortedPagePreview(GroupsView(demoSnapshot: partial), sorts: [:], height: 1_200)
}

/// Nothing read: the error card.
#Preview("Groups & Searches: nothing read") {
    pagePreview(GroupsView(
        demoSnapshot: .failed(.damaged("classic-computer-groups_2026-12-20.json"))))
}

#Preview("Groups & Searches: unmanaged left out") {
    let workspace = WorkspaceStore(demoMode: true)
    workspace.configState.excludeUnmanaged = true
    return pagePreview(GroupsView(), workspace: workspace)
}
#Preview("Groups & Searches, sorted") {
    sortedPagePreview(
        GroupsView(),
        sorts: [
            "tableSort.groups.computer": "type:desc", "tableSort.groups.mobile": "name:asc",
            "tableSort.groups.searches": "displayFields:desc",
        ], height: 2_000)
}
#endif
