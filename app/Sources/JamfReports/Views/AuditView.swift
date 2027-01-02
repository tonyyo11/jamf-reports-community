import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct AuditFinding: Identifiable, Codable {
    let id = UUID()
    let name: String
    let affected: Int
    let category: String
    let recommendation: String
    let severity: String
    /// The Macs behind the finding, for a finding the app computes from the inventory
    /// (`contactGapFindings`). `pro audit` returns counts only, so its findings have none.
    var devices: [String] = []
    /// Devices behind the finding that `devices` leaves out (a capped list).
    var moreDevices = 0
    /// What `devices` lists, for the popover's heading.
    var deviceNoun = L("Macs")
    /// The `MobileFinding` raw value that opens the Mobile Devices list behind the finding.
    var mobileFilter: String?
    /// How the count moved since the previous daily summary ("3 fewer than on 2026-10-18").
    var change: String?

    /// The name to show. `pro audit` names a count of commands across every device type
    /// "Failed MDM commands", which reads as Macs; the raw name still keys matching and drift.
    var label: String { Self.label(forAuditName: name) }

    /// The category for the table and its sort: translated, first letter upper case in the
    /// language's own rules. `capitalized` would upper-case every word of a translation
    /// ("Sécurité Des Appareils") and mis-case a letter that varies by language.
    var shownCategory: String {
        Self.capitalizedFirst(LShown(category), in: Localization.languageLocale)
    }

    static func capitalizedFirst(_ text: String, in locale: Locale) -> String {
        String(text.prefix(1)).uppercased(with: locale) + text.dropFirst()
    }

    static func label(forAuditName name: String) -> String {
        name.trimmingCharacters(in: .whitespaces).lowercased() == "failed mdm commands"
            ? L("Failed MDM commands (commands, all device types)") : name
    }

    var driftKey: String { AuditRows.key(category: category, name: name) }

    /// Human-readable affected count.
    ///
    /// `pro audit` is an instance-config check, not a per-device scan. It
    /// reports `affected: 0` for CRITICAL/WARNING findings when the audit
    /// source has no per-device breakdown — not because zero devices are
    /// affected. Displaying "0" alongside CRITICAL would mislead operators
    /// into thinking no remediation is needed. We show "—" in those cases
    /// so the severity still prompts action while being honest that the
    /// per-device count comes from Security Posture, not this audit source.
    ///
    /// OK findings legitimately carry `affected: 0` (the control passed)
    /// and are excluded from this substitution.
    var affectedDisplay: String { reportedAffected.map(String.init) ?? "—" }

    /// The count, or nil where "0" means "not reported" (the rule above); the Affected column
    /// sorts such a finding last, never as 0.
    var reportedAffected: Int? {
        affected == 0 && level != .passing ? nil : affected
    }

    enum CodingKeys: String, CodingKey {
        case name, affected, category, recommendation, severity
    }

    /// The findings as CSV. Finding text comes from jamf-cli, so each cell goes through
    /// `StaleDeviceService.csvField` (formula sign neutralised, CR/LF/comma/quote quoted). A CSV
    /// is output, so `label` reads English.
    static func csv(_ findings: [AuditFinding]) -> String {
        let header = "Severity,Name,Category,Affected,Recommendation\n"
        let body = Localization.english {
            findings.map { f in
                [f.severity, f.label, f.category, f.affectedDisplay, f.recommendation]
                    .map(StaleDeviceService.csvField)
                    .joined(separator: ",")
            }.joined(separator: "\n")
        }
        return header + body
    }
}

struct UnusedGroup: Identifiable, Codable {
    let id: String
    let name: String
    /// nil when no source reported it: jamf-cli's analyzer prints 0 for every group, so a 0 it
    /// printed is no count and `merging` drops it.
    let memberCount: Int?
    let type: String
    let reason: String?

    fileprivate func withMemberCount(_ count: Int?) -> UnusedGroup {
        UnusedGroup(id: id, name: name, memberCount: count, type: type, reason: reason)
    }

    var reasonLabel: String {
        let trimmed = reason?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? L("Not referenced by any policy or profile.") : trimmed
    }

    /// jamf-cli's `pro group-tools analyze --unused` always returns
    /// `memberCount: 0` regardless of the group's actual size (upstream
    /// limitation). The platform-API `groups` snapshot has the correct value
    /// in `membershipCount`, keyed by `groupJamfProId`. This helper builds the
    /// id → count map from the supplied groups-list JSON and rewrites each
    /// `UnusedGroup`'s `memberCount` to match. With no platform record for an id the count
    /// stays unknown (nil), unless the analyzer printed a non-zero one: its 0 means nothing.
    /// Only COMPUTER rows count: the analyzer lists computer groups, and a mobile group can
    /// share an id (`GroupInventoryService` splits the snapshot the same way).
    static func merging(_ unused: [UnusedGroup], withGroupCounts groupsJSON: Data?) -> [UnusedGroup] {
        guard let data = groupsJSON, let parsed = LenientElement<GroupsListRow>.rows(in: data)
        else { return unused.map { $0.withMemberCount(analyzerCount($0)) } }
        var counts: [String: Int] = [:]
        for row in parsed.rows where row.type?.uppercased() == "COMPUTER" {
            if let id = row.jamfProID, let count = row.membershipCount { counts[id] = count }
        }
        return unused.map { $0.withMemberCount(counts[$0.id] ?? analyzerCount($0)) }
    }

    /// The Members pill: a dash for a group nobody counted, red for an empty one, amber up to
    /// five members, grey above.
    static func memberPill(_ count: Int?) -> (text: String, tone: Pill.Tone) {
        guard let count else { return ("—", .muted) }
        if count == 0 { return ("0", .danger) }
        return ("\(count)", count <= 5 ? .warn : .muted)
    }

    /// The analyzer's count when it is not its default 0.
    private static func analyzerCount(_ group: UnusedGroup) -> Int? {
        group.memberCount.flatMap { $0 > 0 ? $0 : nil }
    }
}

struct AuditView: View {
    /// The findings table's column ideals. Severity holds its widest pill and its title (French
    /// "AVERTISSEMENT", German "Schweregrad"); Category and Affected hold their titles; and
    /// Recommendation never goes below its own title (French "Recommandation" was cut to
    /// "Recomman…"). Severity, Category and Affected also keep room for the sort chevron their
    /// bold title draws once sorted. Finding gives up width first, down to 110 or its own bold
    /// title and chevron where that is wider (Italian "Rilevamento"); Recommendation takes what
    /// is then left of the page's table width. Where that is not enough the table scrolls
    /// sideways instead of cutting a header or a name: the longest languages, and English at
    /// the narrowest window with scroll bars set to always show, where the five columns are
    /// 16 pt over the width `pageTableWidth` models (it holds back the page's own scroller;
    /// with overlay scrollers the card is 17 pt wider and they fit, 2026-12-19 renders). At 94
    /// a finding's name broke inside a word ("Comput-ers with…", read as the opposite of
    /// "without"); at 110 "Gatekeeper" and "Computers" stay whole. The table's `.width(min:)`
    /// reads `findingMinWidth` too: a column's minimum above its ideal puts the table back
    /// over the page.
    nonisolated static func findingMinWidth(title: String = L("Finding")) -> CGFloat {
        PageTableMetrics.headerFit(title, min: 110, ideal: 110, sortable: true).min
    }

    nonisolated static func findingWidths(
        severities: [String] = ManagementDetail.findingSeverityLabels,
        findingTitle: String = L("Finding"),
        title: String = L("Severity"), categoryTitle: String = L("Category"),
        affectedTitle: String = L("Affected"), recommendationTitle: String = L("Recommendation"),
        differentiate: Bool
    ) -> (finding: CGFloat, severity: CGFloat, category: CGFloat, affected: CGFloat,
          recommendation: CGFloat) {
        let severity = PageTableMetrics.pillColumn(
            severities, floor: 72, title: title, glyph: differentiate, sortable: true)
        let category = PageTableMetrics.headerFit(
            categoryTitle, min: 56, ideal: 56, sortable: true).ideal
        let affected = PageTableMetrics.headerFit(
            affectedTitle, min: 64, ideal: 64, sortable: true).ideal
        let title = PageTableMetrics.headerFit(recommendationTitle, min: 0, ideal: 0).ideal
        let floor = findingMinWidth(title: findingTitle)
        let finding = min(130, max(floor, PageTableMetrics.pageTableWidth
            - PageTableMetrics.columnsWidth([0, severity, category, affected, 28, title])))
        let recommendation = max(title, PageTableMetrics.pageTableWidth
            - PageTableMetrics.columnsWidth([finding, severity, category, affected, 28, 0]))
        return (finding, severity, category, affected, recommendation)
    }

    /// The Hygiene table's Type column: its widest pill (Spanish "INTELIGENTE") and its title.
    nonisolated static func groupTypeWidth(
        labels: [String] = [L("Static"), L("Smart")], title: String = L("Type"),
        differentiate: Bool
    ) -> CGFloat {
        PageTableMetrics.pillColumn(
            labels, floor: 64, title: title, glyph: differentiate, sortable: true)
    }

    /// The Hygiene table's ID and Members columns: each holds its title and the sort chevron.
    nonisolated static func hygieneCountWidths(
        idTitle: String = L("ID"), membersTitle: String = L("Members")
    ) -> (id: CGFloat, members: CGFloat) {
        (PageTableMetrics.headerFit(idTitle, min: 44, ideal: 44, sortable: true).ideal,
         PageTableMetrics.headerFit(membersTitle, min: 64, ideal: 64, sortable: true).ideal)
    }

    @Environment(WorkspaceStore.self) private var workspace
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiate
    @State private var bridge = CLIBridge()
    @State private var pendingHalfCopies: PendingHalfCopies?

    @State private var findings: [AuditFinding] = []
    @State private var unusedGroups: [UnusedGroup] = []
    @State private var duplicateSerials: DuplicateSerialService.Snapshot = .empty
    @State private var commandHealth: MDMCommandHealthService.Snapshot = .empty
    /// The open scan round's progress, for the in-progress line; nil when no round is open.
    @State private var scanProgress: DeviceScanPasses.RoundProgress?
    @State private var commandFindings: [AuditFinding] = []
    @State private var contactGapList: [AuditFinding] = []
    @State private var managementCard: ManagementCard?
    @State private var serverHealth: ServerHealth?
    @State private var deploymentCard: DeploymentHealthCard?
    @State private var managementSettings: ManagementSettings?
    /// config.yaml is there and does not load: the cards below judge by the built-in defaults.
    @State private var configUnreadable = false
    @State private var mobileFindingList: [AuditFinding] = []
    /// The profile's load and a scope reload both read the mobile findings: the later one paints.
    @State private var mobileReads = ReadSequence()
    /// The cached load runs from the task and from several refreshes; the latest paints.
    @State private var cachedReads = ReadSequence()
    /// Config Doctor runs again after an answer to one of its rows: the latest run paints.
    @State private var doctorReads = ReadSequence()
    /// A saved-scope change that arrived while the load ran: read once the load lands.
    @State private var scopeReloads = PendingReload()
    @State private var mobileScopeNote: FleetScopeNote?
    @State private var mobileListUnreadable = false

    @State private var isRunningAudit = false
    @State private var isRunningHygiene = false
    @State private var lastAuditDate: Date?
    @State private var lastHygieneDate: Date?
    /// The workspace whose cached audit has been read; until it matches, the screen says it is
    /// loading rather than "Never" and empty, which read as no audit and offered Collect now.
    @State private var loadedKey: String?
    /// Set as soon as the findings are read, so the table shows while the cards below load.
    @State private var findingsLoadedKey: String?
    @State private var selectedFinding: AuditFinding?
    @State private var selectedCommandFinding: AuditFinding?
    @State private var newFindingKeys: Set<String> = []
    @State private var resolvedFindings: [AuditFinding] = []
    /// The Platform checks belong in the findings but their snapshot is missing or unreadable.
    @State private var platformChecksNotRead = false
    /// The newest audit or group analysis snapshot is there and is not a list: not "Never", and
    /// not an audit that found nothing.
    @State private var auditNotRead = false
    @State private var hygieneNotRead = false
    /// The data folder itself was refused, so both "not read" banners name the folder setting.
    @State private var dataFolderRefusal: WorkspacePaths.DataDirRefusal?
    @State private var platformStamp: AuditRows.PlatformStamp?
    /// A previous audit snapshot was read, so the two drift values above mean something.
    @State private var hasPreviousAudit = false

    @State private var selectedTab = 0
    @State private var query = ""
    /// Each table's sort, kept per Mac as `<column>:asc|desc` (`TableSort`); "" is the default.
    @AppStorage("tableSort.audit.findings") private var findingsSortRaw = ""
    @AppStorage("tableSort.audit.hygiene") private var hygieneSortRaw = ""
    @State private var showExportError = false
    @State private var exportError: String? = nil
    @FocusState private var isSearchFocused: Bool

    // PR-10 / threat-model T-11: surface unverified-snapshot state.
    @State private var integritySummary: SnapshotManifest.WorkspaceVerificationSummary?

    // Config Doctor (EPIC #182) — third "Config" segment.
    @State private var doctorReport: DoctorReport?
    /// The save the confirmation sheet asks about; set by the Config Doctor row's button.
    @State private var pendingTreatAsShared: PendingTreatAsShared?
    @State private var pendingStopTreatingAsShared: PendingStopTreatingAsShared?

    /// `selectedTab` lets a preview open the Hygiene tab.
    init(selectedTab: Int = 0) { _selectedTab = State(initialValue: selectedTab) }

    private var findingsSort: Binding<[TableSort<AuditFinding>]> {
        TableSort.binding(
            raw: $findingsSortRaw,
            default: Self.findingDefaultSort,
            columns: Self.findingColumns)
    }

    /// The default is the order the table has always opened in; a source-ordered table has none.
    private var hygieneSort: Binding<[TableSort<UnusedGroup>]> {
        TableSort.binding(
            raw: $hygieneSortRaw,
            default: Self.hygieneDefaultSort,
            columns: Self.hygieneColumns)
    }

    /// The findings that match the search, in the order the source gave them.
    private var matchingFindings: [AuditFinding] { Self.matching(findings, query: query) }

    /// The search reads what the table shows: the label and the translated category.
    static func matching(_ findings: [AuditFinding], query: String) -> [AuditFinding] {
        findings.filter { finding in
            query.isEmpty || finding.label.localizedStandardContains(query)
                || finding.shownCategory.localizedStandardContains(query)
        }
    }

    /// The matches in the table's sort. The tables sort in `body`: they hold tens of rows, and
    /// `table-sort` shows in Instruments if one ever grows. Read it once per table, and count
    /// rows from `matchingFindings` or `unusedGroups`, which do not sort.
    private var filteredFindings: [AuditFinding] {
        AppLogger.signpost("table-sort") {
            TableSort.sorted(
                matchingFindings, by: findingsSort.wrappedValue.first,
                value: Self.findingSortValue)
        }
    }

    private var sortedHygiene: [UnusedGroup] {
        AppLogger.signpost("table-sort") {
            TableSort.sorted(
                unusedGroups, by: hygieneSort.wrappedValue.first, value: Self.hygieneSortValue)
        }
    }

    private var maxAffected: Int {
        max(findings.map(\.affected).max() ?? 0, 1)
    }

    private var criticalCount: Int {
        findings.filter { $0.level == .critical }.count
    }

    private var warningCount: Int {
        findings.filter { $0.level == .warning }.count
    }

    private var openFindingCount: Int { findings.openCount }

    private var categoryCount: Int {
        Set(findings.map { $0.category.lowercased() }).count
    }

    var body: some View {
        ScrollViewReader { proxy in
            page
                // The Overview's Needs attention tile asks for the Mobile Devices card, which
                // loads after the screen opens; scroll once it has findings to show.
                .onChange(of: workspace.pendingAuditSection, initial: true) {
                    scrollToPendingSection(proxy)
                }
                .onChange(of: mobileFindingList.count) { scrollToPendingSection(proxy) }
                .onDisappear { workspace.pendingAuditSection = nil }
        }
    }

    private func scrollToPendingSection(_ proxy: ScrollViewProxy) {
        guard workspace.pendingAuditSection == MobileDevicesSection.anchorID,
              !mobileFindingList.isEmpty else { return }
        workspace.pendingAuditSection = nil
        selectedTab = 0
        Task { @MainActor in
            await Task.yield()
            withAnimation { proxy.scrollTo(MobileDevicesSection.anchorID, anchor: .top) }
        }
    }

    private var pageContent: some View {
        PageScaffold {
            header

            if !workspace.demoMode && selectedTab != 2 && !isLoading {
                let auditCacheSource = CacheSource.from(
                    snapshotDate: lastAuditDate, kind: "audit", unread: auditNotRead)
                let hygieneCacheSource = CacheSource.from(
                    snapshotDate: lastHygieneDate, kind: "group-tools-analyze",
                    unread: hygieneNotRead)
                // The audit snapshot comes from the refresh tier; group hygiene is only written by
                // its own Analyze Groups run, which a collect does not repeat.
                if selectedTab == 0 {
                    CollectNowBanner(source: auditCacheSource, tiers: [.refresh])
                } else {
                    StaleDataBanner(source: hygieneCacheSource)
                }
            }

            HStack(spacing: 16) {
                SegmentedControl(
                    selection: Binding(
                        get: { auditTabKey(selectedTab) },
                        set: { selectedTab = auditTabIndex($0) }
                    ),
                    options: [
                        ("Audit", L("Health Audit"), "shield.checkered"),
                        ("Hygiene", L("Group Hygiene"), "wand.and.stars"),
                        ("Config", L("Config Doctor"), "stethoscope")
                    ]
                )
                .layoutPriority(1)

                if selectedTab == 0 {
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Theme.Colors.fgMuted)
                        TextField("Search findings", text: $query)
                            .textFieldStyle(.plain)
                            .font(.callout)
                            .foregroundStyle(Theme.Colors.fg)
                            .focused($isSearchFocused)
                    }
                    .padding(.horizontal, 10)
                    .frame(minWidth: 120, idealWidth: 240, maxWidth: 240)
                    .frame(height: 28)
                    .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .strokeBorder(Theme.Colors.fieldBorder, lineWidth: 0.5)
                    )
                }

                Spacer()
            }

            switch selectedTab {
            case 0: auditSection
            case 1: hygieneSection
            default: configSection
            }
        }
        .task(id: loadKey) {
            await loadCached()
        }
        .task(id: doctorTaskKey) {
            loadDoctorReport()
        }
        .onChange(of: workspace.savedScopeLoadKey()) {
            guard !workspace.demoMode, scopeReloads.request(whileLoading: isLoading) else { return }
            Task { await loadMobileFindings(profile: workspace.profile) }
        }
        .onChange(of: AutomationHealthModel.shared.openConfigDoctorRequested, initial: true) {
            // The health banner's "Review" button asks for the Config Doctor segment.
            guard AutomationHealthModel.shared.openConfigDoctorRequested else { return }
            AutomationHealthModel.shared.openConfigDoctorRequested = false
            selectedTab = 2
        }
        .onReceive(NotificationCenter.default.publisher(for: .refreshActiveTab)) { _ in
            switch selectedTab {
            case 0: reloadThenRun(runAudit)
            case 1: reloadThenRun(runHygiene)
            default: loadDoctorReport()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .focusSearch)) { _ in
            if selectedTab == 0 { isSearchFocused = true }
        }
        .alert("Export Failed", isPresented: $showExportError) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(exportError ?? L("Unknown error"))
        }
    }

    /// The confirmations sit apart from `pageContent`: as one chain the preview build's
    /// type-checker gave up (Xcode 27.3) once the half-copy dialog joined the others.
    private var page: some View {
        pageContent
        .confirmationDialog(
            workspace.pendingAccountNameReduce.map(Self.accountNameReduceTitle)
                ?? L("Remove account names?"),
            isPresented: accountNameReduceConfirmation, titleVisibility: .visible,
            presenting: workspace.pendingAccountNameReduce
        ) { pending in
            Button(L("Remove account names"), role: .destructive) {
                runAccountNameReduce(pending)
            }
            Button("Cancel", role: .cancel) {}
        } message: { pending in
            Text(Self.accountNameReduceMessage(pending))
        }
        .sheet(item: $pendingTreatAsShared) { pending in
            SharedWorkspaceSheet.treating(pending.shown) { runTreatAsShared(pending) }
        }
        .confirmationDialog(
            pendingHalfCopies.map { Self.halfCopyTitle($0.found) } ?? "",
            isPresented: Binding(
                get: { pendingHalfCopies != nil },
                set: { if !$0 { pendingHalfCopies = nil } }),
            titleVisibility: .visible, presenting: pendingHalfCopies
        ) { pending in
            Button(L("Move")) { runHalfCopyMove(pending) }
            Button("Cancel", role: .cancel) {}
        } message: { pending in
            Text(Self.halfCopyMessage)
        }
        .sheet(item: $pendingStopTreatingAsShared) { pending in
            SharedWorkspaceSheet.stopping(pending.plan) { runStopTreatingAsShared(pending) }
        }
    }

    private var header: some View {
        PageHeader(
            kicker: L("Health & Hygiene"),
            breadcrumbs: [Breadcrumb(label: L("Overview"), action: { navigateToOverview() })],
            title: auditTabTitle(selectedTab),
            subtitle: auditTabSubtitle(selectedTab),
            // The demo's run dates are fixed; an age measured from today would grow
            // for as long as the demo stays open. "Last run" below still shows them.
            lastModified: workspace.demoMode ? nil : auditTabLastModified(selectedTab),
            wrapsTrailing: true
        ) {
            VStack(alignment: .trailing, spacing: 6) {
                if selectedTab != 2 {
                    Self.runLine(
                        tab: selectedTab, loading: isLoading,
                        audit: lastAuditDate, auditNotRead: auditNotRead,
                        hygiene: lastHygieneDate, hygieneNotRead: hygieneNotRead)
                }
                HStack(spacing: 8) {
                    if selectedTab == 0 {
                        PNPButton(
                            title: isRunningAudit ? L("Audit running…") : L("Run Audit"),
                            icon: isRunningAudit ? "hourglass" : "play.fill",
                            style: .gold
                        ) {
                            runAudit()
                        }
                        .disabled(isRunningAudit || workspace.demoMode || dataFolderRefusal != nil)
                        .help("Run a fresh audit against this workspace.")
                        PNPButton(title: L("Export Findings"), icon: "square.and.arrow.up", style: .neutral) {
                            Task { await exportFindings() }
                        }
                        .disabled(findings.isEmpty || workspace.demoMode)
                        .help("Export all audit findings to a CSV file")
                    } else if selectedTab == 1 {
                        PNPButton(title: L("Copy IDs"), icon: "doc.on.doc", style: .neutral) {
                            copyGroupIDs()
                        }
                        .disabled(unusedGroups.isEmpty)
                        .help("Copy the comma-separated list of unused group IDs to the clipboard.")
                        PNPButton(title: L("Copy All"), icon: "doc.on.clipboard", style: .neutral) {
                            copyAllGroups()
                        }
                        .disabled(unusedGroups.isEmpty)
                        .help("Copy all unused group IDs and names as tab-separated values")
                        PNPButton(
                            title: isRunningHygiene ? L("Analyzing…") : L("Analyze Groups"),
                            icon: isRunningHygiene ? "hourglass" : "magnifyingglass",
                            style: .gold
                        ) {
                            runHygiene()
                        }
                        .disabled(
                            isRunningHygiene || workspace.demoMode || dataFolderRefusal != nil)
                        .help("Find computer groups not referenced by any policy or profile.")
                    } else {
                        PNPButton(title: L("Re-check"), icon: "arrow.clockwise", style: .gold) {
                            loadDoctorReport()
                        }
                        .disabled(workspace.demoMode)
                        .help("Re-validate config.yaml against the newest CSV and cached EA results.")
                    }
                }
            }
        }
    }

    // MARK: - Config Doctor (EPIC #182)

    private func auditTabKey(_ index: Int) -> String {
        switch index { case 0: "Audit"; case 1: "Hygiene"; default: "Config" }
    }

    private func auditTabIndex(_ key: String) -> Int {
        switch key { case "Audit": 0; case "Hygiene": 1; default: 2 }
    }

    private func auditTabTitle(_ index: Int) -> String {
        switch index {
        case 0: L("Instance Health Audit")
        case 1: L("Computer Group Hygiene")
        default: L("Config Doctor")
        }
    }

    private func auditTabSubtitle(_ index: Int) -> String {
        switch index {
        case 0: L("Automated checks for security, compliance, and hygiene")
        case 1: L("Identifying unused or redundant configuration objects")
        default: L("Validating config.yaml against the collected jamf-cli snapshots")
        }
    }

    private func auditTabLastModified(_ index: Int) -> Date? {
        switch index { case 0: lastAuditDate; case 1: lastHygieneDate; default: nil }
    }

    /// Reloads too when the window's watch over the background item concludes or clears.
    private var doctorTaskKey: String {
        let item = AutomationHealthModel.shared.issues.compactMap(\.ticker)
        return "\(workspace.profile)|\(selectedTab == 2)|\(item)"
    }

    private func loadDoctorReport() {
        let ticket = doctorReads.begin()
        guard selectedTab == 2, !workspace.demoMode else {
            doctorReport = nil
            return
        }
        let profile = workspace.profile
        let issues = AutomationHealthModel.shared.issues
        doctorReport = nil
        Task {
            // run() touches the filesystem (config + EA results); keep it off the
            // main actor so a large ea-results JSON never blocks the UI.
            let report = await Task.detached {
                ConfigDoctorService.run(profile: profile, ticker: {
                    ConfigDoctorService.verdictBesideTheWindow(
                        ConfigDoctorService.liveBackgroundItemVerdict(), issues: issues)
                })
            }.value
            guard workspace.profile == profile, selectedTab == 2,
                  doctorReads.isLatest(ticket) else { return }
            doctorReport = report
        }
    }

    private func runDoctorAction(_ action: DoctorAction) {
        switch action {
        case .confirmSharedConfig(let drifts):
            let profile = workspace.profile
            answerSharedConfig(success: L("Shared config confirmed on this Mac")) {
                try SharedConfigPin.confirmShown(profile: profile, drifts: drifts)
            }
        case .acknowledgeFirstSightReview(let entries):
            let profile = workspace.profile
            answerSharedConfig(success: L("First-sight values confirmed on this Mac")) {
                try SharedConfigPin.acknowledgeFirstSightReview(profile: profile, shown: entries)
            }
        case .reduceAccountNames(let profile):
            Task { await workspace.requestAccountNameReduce(profile: profile) }
        case .treatAsShared(let profile, let shown):
            pendingTreatAsShared = PendingTreatAsShared(profile: profile, shown: shown)
        case .moveHalfCopiedBackups(let profile, let found):
            pendingHalfCopies = PendingHalfCopies(profile: profile, found: found)
        case .stopTreatingAsShared(let profile, let plan):
            pendingStopTreatingAsShared = PendingStopTreatingAsShared(profile: profile, plan: plan)
        }
    }

    /// What the "Move these folders" confirmation was opened for.
    struct PendingHalfCopies: Equatable {
        let profile: String
        let found: HalfCopiedBackups.Found
    }

    /// The confirmation's button: moves the folders the row listed, for the workspace it named,
    /// says what moved and what stayed, then reloads the Doctor.
    private func runHalfCopyMove(_ pending: PendingHalfCopies) {
        Task {
            do {
                let result = try await Task.detached {
                    try HalfCopiedBackups.move(profile: pending.profile, shown: pending.found)
                }.value
                workspace.toast = Self.halfCopyToast(result, of: pending.found.folders.count)
            } catch HalfCopiedBackups.MoveError.changedSinceShown {
                workspace.toast = Toast(
                    message: L("Not moved: the folders changed since this row was shown"),
                    style: .warning)
            } catch HalfCopiedBackups.MoveError.destinationExists {
                workspace.toast = Toast(
                    message: L("Not moved: the folder to move them into is already there. Try again in a moment"),
                    style: .warning)
            } catch HalfCopiedBackups.MoveError.unavailable(let reason) {
                workspace.toast = Toast(
                    message: L("Not moved: \(ConfigSchema.displayText(reason))"), style: .warning)
            } catch {
                workspace.toast = Toast(
                    message: L("Not moved: \(ConfigSchema.displayText(error.localizedDescription))"),
                    style: .danger)
            }
            loadDoctorReport()
        }
    }

    /// Says only what the result shows: how many moved, and how many stayed with the first reason.
    nonisolated static func halfCopyToast(_ result: HalfCopiedBackups.Moved, of total: Int) -> Toast {
        let into = ConfigSchema.displayText(result.destination.lastPathComponent)
        guard let first = result.stayed.first else {
            return Toast(
                message: result.moved.count == 1
                    ? L("Moved 1 folder into \(into) in the merged folder")
                    : L("Moved \(result.moved.count) folders into \(into) in the merged folder"),
                style: .success)
        }
        let stayed = result.stayed.count
        let which = ConfigSchema.displayText(first.name)
        let reason = ConfigSchema.displayText(first.reason)
        return Toast(
            message: stayed == 1
                ? L("Moved \(result.moved.count) of \(total) folders into \(into) in the merged folder. Stayed where it was: \(which) (\(reason))")
                : L("Moved \(result.moved.count) of \(total) folders into \(into) in the merged folder. \(stayed) stayed where they were, starting with \(which) (\(reason))"),
            style: .warning)
    }

    /// The confirmation's title: what moves, with its size when it is known.
    nonisolated static func halfCopyTitle(_ found: HalfCopiedBackups.Found) -> String {
        let count = found.folders.count
        let size = found.totalBytes.map { FileDisplay.size($0) }
        switch (count == 1, size) {
        case (true, let size?): return L("Move 1 hidden folder (\(size)) to the merged folder?")
        case (true, nil): return L("Move 1 hidden folder to the merged folder?")
        case (false, let size?): return L("Move \(count) hidden folders (\(size)) to the merged folder?")
        case (false, nil): return L("Move \(count) hidden folders to the merged folder?")
        }
    }

    nonisolated static var halfCopyMessage: String {
        L("Nothing is deleted. The folders move into a new folder inside the merged folder beside your workspaces, with the leading dot taken off each name so Finder lists them. A folder that cannot move stays where it is and the row still lists it.")
    }

    /// Runs one answer to a shared-config row off the main actor, says how it went, and reloads
    /// the Doctor and the banner.
    private func answerSharedConfig(
        success: String,
        changed: String = L("Not confirmed: the value changed since this row was shown"),
        unreadable: String = L("Not confirmed: config.yaml cannot be read now. The Config Doctor row says why."),
        failed: @escaping (String) -> String = { L("Could not confirm · \($0)") },
        _ answer: @escaping @Sendable () throws -> Void
    ) {
        Task {
            do {
                try await Task.detached { try answer() }.value
                workspace.toast = Toast(message: success, style: .success)
            } catch SharedConfigPin.ConfirmError.changedSinceShown {
                workspace.toast = Toast(message: changed, style: .warning)
            } catch SharedConfigPin.ConfirmError.alreadyPinned {
                workspace.toast = Toast(
                    message: L("Nothing to do: this Mac already pins this workspace"),
                    style: .warning)
            } catch SharedConfigPin.ConfirmError.configUnreadable {
                workspace.toast = Toast(message: unreadable, style: .warning)
            } catch SharedConfigPin.ConfirmError.reviewChanged(let key) {
                workspace.toast = Toast(
                    message: L("Not confirmed: \(key.rawValue) changed since this row was shown"),
                    style: .warning)
            } catch {
                workspace.toast = Toast(
                    message: failed(error.localizedDescription), style: .danger)
            }
            // A confirmed product or Protect login changes what the tabs and cards show.
            workspace.refreshEnvironmentProducts()
            loadDoctorReport()
            await workspace.refreshDataFreshness()
        }
    }

    /// The confirmation's button: runs for the workspace the row named, then reloads the Doctor.
    private func runAccountNameReduce(_ pending: PendingAccountNameReduce) {
        Task {
            if let toast = await workspace.runConfirmedAccountNameReduce(
                profile: pending.profile, confirmedMerged: pending.merged) {
                workspace.toast = toast
            }
            loadDoctorReport()
        }
    }

    nonisolated static func accountNameReduceTitle(_ pending: PendingAccountNameReduce) -> String {
        L("Remove account names from saved snapshots in \(ConfigSchema.displayText(pending.profile))?")
    }

    /// What the reducers remove (`accountNameReducer(forKind:)`, `deviceCacheReducer`), in the
    /// CHANGELOG's words, and what stays.
    nonisolated static func accountNameReduceMessage(_ pending: PendingAccountNameReduce) -> String {
        let folder = pending.dataFolder.isEmpty
            ? L("this workspace's data folder")
            : ConfigSchema.fullDisplayText(pending.dataFolder).text
        let message = L("""
            This cannot be undone. It removes account names and purchasing details from the saved \
            computer, mobile device, app and profile status and enrollment snapshots in \(folder), \
            which other Macs may read, from the copies retention moved to the workspace's archive, \
            and from Device Lookup's saved copies: logged-in, FileVault, MDM-capable and Shared \
            iPad users, the management account's name, real names, phone numbers, positions, \
            rooms, the usernames in status rows, lost-mode text, enrollment contact fields, and \
            purchasing details (on Macs, all but the PO date). The assigned user's username and \
            email stay. Jamf does not keep the earlier values, so they cannot be collected again, \
            and copies in a sync provider's history or a backup are not reached.
            """)
        guard pending.changesMerged else { return message }
        return message + " "
            + L("""
                It also changes the merged workspace folders that are ready now and do not keep \
                account names. They can hold files from another workspace.
                """)
    }

    /// The sheet's text, from the lists the row showed: what is held, what stays in use for a
    /// review, then every consequence of the pin (`ConfigDoctorService.treatAsSharedConsequences`).
    nonisolated static func treatAsSharedMessage(_ shown: SharedConfigPin.TreatAsShared) -> String {
        var lines: [String] = []
        if !shown.held.isEmpty {
            lines.append(L("Held until you Confirm: \(Localization.joined(shown.held.map(\.key.rawValue)))"))
        }
        if !shown.review.isEmpty {
            lines.append(L("Kept in use and listed for review: \(Localization.joined(shown.review.map(\.key.rawValue)))"))
        }
        if shown.held.isEmpty && shown.review.isEmpty {
            lines.append(L("Nothing in config.yaml is held now."))
        }
        lines.append(L("A later change to a pinned value waits for your Confirm."))
        return (lines + ConfigDoctorService.treatAsSharedConsequences()).joined(separator: "\n\n")
    }

    /// The stop confirmation's text: what is released from config.yaml, then what changes with it.
    nonisolated static func stopTreatingAsSharedMessage(
        _ plan: SharedConfigPin.StopTreatingAsShared
    ) -> String {
        let released = plan.released.isEmpty
            ? L("No value is waiting for a Confirm.")
            : L("Waiting for your Confirm now; each takes effect from config.yaml, in the app, in scheduled runs and in the command line:")
                + " " + Localization.joinedNarrow(plan.released.map(\.key.rawValue))
        return ([L("Stopping releases this Mac's pin. config.yaml and other Macs are not changed."),
                 released] + ConfigDoctorService.stopTreatingAsSharedEffects())
            .joined(separator: "\n\n")
    }

    /// The confirmation's button: saves the pin for the workspace the row was built for, even if
    /// another workspace is open by now, and only while what it would hold is still what the row
    /// listed.
    private func runTreatAsShared(_ pending: PendingTreatAsShared) {
        answerSharedConfig(
            success: L("This workspace is now pinned on this Mac"),
            changed: L("Not saved: what would be held changed since this row was shown. Check the row, then try again")
        ) {
            try SharedConfigPin.treatAsShared(profile: pending.profile, shown: pending.shown)
        }
    }

    /// What the "Treat as shared" confirmation was opened for.
    struct PendingTreatAsShared: Equatable, Identifiable {
        let profile: String
        let shown: SharedConfigPin.TreatAsShared
        var id: String { profile }
    }

    /// The stop confirmation's button: removes the pin for the workspace the row was built for,
    /// only while what it would release is still what the row listed.
    private func runStopTreatingAsShared(_ pending: PendingStopTreatingAsShared) {
        answerSharedConfig(
            success: L("This Mac no longer pins this workspace"),
            changed: L("Not stopped: what would be released changed since this row was shown. Check the row, then try again"),
            unreadable: L("Not stopped: config.yaml cannot be read now. The Config Doctor row says why."),
            failed: { L("Could not stop · \($0)") }
        ) {
            try SharedConfigPin.stopTreatingAsShared(profile: pending.profile, shown: pending.plan)
        }
    }

    /// What the stop confirmation was opened for.
    struct PendingStopTreatingAsShared: Equatable, Identifiable {
        let profile: String
        let plan: SharedConfigPin.StopTreatingAsShared
        var id: String { profile }
    }

    private var accountNameReduceConfirmation: Binding<Bool> {
        Binding(
            get: { workspace.pendingAccountNameReduce != nil },
            set: { if !$0 { workspace.pendingAccountNameReduce = nil } })
    }

    @ViewBuilder
    private var configSection: some View {
        if workspace.demoMode {
            Card(padding: 24) {
                EmptyStateView(
                    systemImage: "stethoscope",
                    title: L("Config Doctor"),
                    message: L("Switch to a real workspace to validate its config.yaml.")
                )
            }
        } else if let report = doctorReport {
            VStack(alignment: .leading, spacing: 16) {
                doctorSummaryStrip(report)
                if report.failCount == 0 && report.warnCount == 0 {
                    Card(padding: 24) {
                        EmptyStateView(
                            systemImage: "checkmark.seal.fill",
                            title: L("Configuration looks healthy"),
                            message: L("No errors or warnings. Passing checks are listed below.")
                        )
                    }
                }
                doctorRowsCard(report)
            }
        } else {
            Card(padding: 24) {
                EmptyStateView(
                    systemImage: "stethoscope",
                    title: L("Checking configuration…"),
                    message: L("Reading config.yaml and cached EA results.")
                )
            }
        }
    }

    private func doctorSummaryStrip(_ report: DoctorReport) -> some View {
        HStack(spacing: 10) {
            CompactMetricTile(label: L("Passing"), value: "\(report.passCount)", tone: .teal)
            CompactMetricTile(label: L("Suggestions"), value: "\(report.suggestCount)", tone: .gold)
            CompactMetricTile(label: L("Warnings"), value: "\(report.warnCount)", tone: .warn)
            CompactMetricTile(label: L("Errors"), value: "\(report.failCount)", tone: .danger)
        }
    }

    private func doctorRowsCard(_ report: DoctorReport) -> some View {
        Card(padding: 0) {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    SectionHeader(title: L("Checks"))
                    Spacer()
                    Pill(text: L("\(report.rows.count) total"), tone: .muted)
                }
                .padding(16)
                Divider().background(Theme.Colors.hairline)
                VStack(spacing: 0) {
                    ForEach(Array(report.rows.enumerated()), id: \.element.id) { idx, row in
                        DoctorRowView(
                            row: row, onAction: runDoctorAction,
                            reduce: workspace.accountNameReduce,
                            onStop: { workspace.stopAccountNameReduce() })
                        if idx < report.rows.count - 1 {
                            Divider().background(Theme.Colors.hairline)
                        }
                    }
                }
            }
        }
    }

    private func navigateToOverview() {
        NotificationCenter.default.post(
            name: .navigateToTab,
            object: nil,
            userInfo: ["tab": Tab.overview.rawValue]
        )
    }

    @ViewBuilder
    private var auditSection: some View {
        if findingsLoadedKey != loadKey {
            ScreenLoadingCard(what: L("audit findings"))
        } else {
            auditContent
        }
    }

    private var auditContent: some View {
        VStack(alignment: .leading, spacing: 16) {
            Self.integrityCard(integritySummary, contrast: contrast)
            if platformChecksNotRead {
                InlineBanner(icon: "info.circle", tone: .info) {
                    Text(L("The Platform API checks are not in these findings: their snapshot is missing or could not be read."))
                        .font(.footnote)
                        .foregroundStyle(Theme.Colors.fg2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            // Said with the unread-audit warning when both show: two at once cut each other off.
            let failedRun = platformStamp.flatMap { stamp -> String? in
                guard stamp.lastRunFailed else { return nil }
                let date = FileDisplay.date(stamp.date)
                return L("The last run of the Platform API checks failed. Their findings are from \(date).")
            }
            if auditNotRead {
                UnreadSnapshotBanner(
                    text: dataFolderRefusal.map { SourcesView.dataFolderNotUsedText($0) }
                        ?? L("The latest audit snapshot could not be read, so its findings are not listed. Run an audit to replace it."),
                    also: failedRun)
            }
            if let platformStamp {
                let date = FileDisplay.date(platformStamp.date)
                let note = failedRun ?? L("Platform API checks as of \(date).")
                InlineBanner(icon: platformStamp.lastRunFailed ? "exclamationmark.triangle" : "info.circle",
                             tone: platformStamp.lastRunFailed ? .warn : .info,
                             announcement: auditNotRead ? nil : failedRun) {
                    Text(note)
                        .font(.footnote)
                        .foregroundStyle(Theme.Colors.fg2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if findings.isEmpty {
                // An unread audit is not "none yet": its banner above says what happened.
                if !auditNotRead {
                    EmptyStateView(
                        systemImage: "shield.checkered",
                        title: L("No audit findings yet"),
                        message: L("Run an audit from this screen to scan your Jamf instance configuration.")
                    )
                    .frame(maxWidth: .infinity, minHeight: 300)
                    .padding(20)
                }
            } else {
                auditSummaryStrip
                aiInsightCard
                let widths = Self.findingWidths(differentiate: differentiate)
                Card(padding: 0) {
                    Table(filteredFindings, sortOrder: findingsSort) {
                        TableColumn("Finding", sortUsing: findingToken(.finding)) { f in
                            HStack(spacing: 8) {
                                Rectangle()
                                    .fill(f.level == .critical
                                          ? Theme.Colors.danger
                                          : Color.clear)
                                    .frame(width: 3)
                                    .frame(maxHeight: .infinity)
                                severityIcon(f.level)
                                Text(f.label).font(.callout.weight(.semibold)).lineLimit(2)
                                    .tableCellText(f.label)
                                if newFindingKeys.contains(f.driftKey) {
                                    Pill(text: L("New"), tone: .gold, icon: "sparkle")
                                        .transition(.scale.combined(with: .opacity))
                                }
                            }
                            .motionSafeAnimation(.spring(response: 0.35, dampingFraction: 0.7),
                                       value: newFindingKeys.contains(f.driftKey))
                            // A uniform row, whether a name or a recommendation wraps.
                            .frame(minHeight: 34)
                        }
                        // The table shares spare width out evenly, so the three middle columns
                        // are capped and the two text columns take what is left. Recommendation's
                        // ideal is what the others leave of the page's table width, so the ideals
                        // and their spacing (`columnsWidth`) fit the card.
                        .width(min: Self.findingMinWidth(), ideal: widths.finding, max: 220)
                        TableColumn("Severity", sortUsing: findingToken(.severity)) { f in
                            Pill(text: ManagementDetail.severityValue(f.severity), tone: f.pillTone)
                        }
                        .width(min: widths.severity, ideal: widths.severity,
                               max: max(90, widths.severity))
                        TableColumn("Category", sortUsing: findingToken(.category)) { f in
                            let category = f.shownCategory
                            Text(category).font(.footnote).tableCellText(category)
                        }
                        .width(min: widths.category, ideal: widths.category,
                               max: max(100, widths.category))
                        TableColumn(
                            "Affected", sortUsing: findingToken(.affected, order: .reverse)
                        ) { f in
                            AffectedBar(
                                value: f.affected,
                                maxValue: maxAffected,
                                tone: f.pillTone,
                                displayText: f.affectedDisplay
                            )
                            .countHelp(.auditAffected(f), shown: f.affectedDisplay)
                            .spokenDash(f.affectedDisplay)
                        }
                        .width(min: widths.affected, ideal: widths.affected,
                               max: max(120, widths.affected))
                        TableColumn("Recommendation") { f in
                            Text(f.recommendation)
                                .font(.footnote)
                                .foregroundStyle(Theme.Text.tertiary(contrast))
                                .lineLimit(2)
                                .tableCellText(f.recommendation)
                        }
                        .width(min: PageTableMetrics.headerFit(
                            L("Recommendation"), min: 0, ideal: 0).ideal,
                            ideal: widths.recommendation)
                        TableColumn("") { f in
                            Button { selectedFinding = f } label: {
                                Image(systemName: "info.circle")
                            }
                            .buttonStyle(.plain)
                            .help(L("Details"))
                            .accessibilityLabel(L("Details"))
                        }
                        .width(28)
                    }
                    .pageTableHeight(
                        rows: matchingFindings.count, rowHeight: PageTableMetrics.wrappedRowHeight,
                        columns: [widths.finding, widths.severity, widths.category,
                                  widths.affected, 28, widths.recommendation])
                    .popover(item: $selectedFinding) { finding in
                        FindingDetailPopover(finding: finding, tone: finding.pillTone)
                    }
                }
                resolvedSection
            }
            duplicateSerialsSection
            commandHealthSection
            ContactGapSection(findings: contactGapList)
            if configUnreadable {
                Text(L("config.yaml could not be read, so the cards below use the app's default levels and cache-age limit. Fix it in Config Doctor."))
                    .font(.caption).foregroundStyle(Theme.Text.tertiary(contrast))
            }
            ManagementHealthSection(card: managementCard)
            if workspace.environmentProducts.has(.jamfPro) {
                ServerHealthSection(health: serverHealth)
                // Both sources are Mac-only, so a mobile-only fleet never collects them.
                if workspace.environmentProducts.composition != .mobileOnly {
                    DeploymentHealthSection(card: deploymentCard)
                }
                ManagementSettingsSection(
                    settings: managementSettings,
                    mobileOnly: workspace.environmentProducts.composition == .mobileOnly,
                    now: workspace.demoMode ? DemoData.referenceDate : Date())
            }
            MobileDevicesSection(
                findings: mobileFindingList, scopeNote: mobileScopeNote,
                listUnreadable: mobileListUnreadable)
                .id(MobileDevicesSection.anchorID)
        }
    }

    /// macOS 27, opt-in: which audit findings to work first and what changed since the
    /// previous audit. The card hides itself while `ai.enabled` is off; the input is built
    /// only where it can show.
    @ViewBuilder
    private var aiInsightCard: some View {
        if AIInsightCard.isOffered(demoMode: workspace.demoMode) {
            AIInsightCard(
                title: L("AI Audit Insight"),
                idleText: L("Suggest which audit findings to work first and what changed since the previous audit, using on-device intelligence."),
                provenanceText: L("AI-generated from the audit findings on this screen — verify against the table below."),
                input: Localization.english { FleetInsightInput.audit(
                    findings: findings,
                    drift: hasPreviousAudit ? (newFindingKeys, resolvedFindings) : nil,
                    mobile: FleetInsightInput.mobileAuditCounts(
                        mobileFindingList, staleDays: workspace.configState.staleRule.days)) }
            )
        }
    }

    /// v1.23.0+ data-integrity check: computer records sharing a serial number.
    /// A logic-board swap re-enrolls as a fresh record, so the old and new
    /// records collide on serial — which breaks serial-joined lookups
    /// everywhere (jamf-cli's own `--serial` resolution and any of this app's
    /// serial-keyed correlation). Independent of the `pro audit` findings
    /// table above: it renders from its own `duplicate-serials` collect kind,
    /// so it's visible even before the operator has run an audit this
    /// session. DRAFT — needs visual verification at
    /// `PageScaffold.minSupportedWidth`.
    @ViewBuilder
    private var duplicateSerialsSection: some View {
        if duplicateSerials.readFailed {
            Text("Couldn't read the duplicate-serials data — its folder is not used or the file is damaged. See Settings → Logging for the collect warning.")
                .font(.caption)
                .foregroundStyle(Theme.Text.tertiary(contrast))
        } else if !duplicateSerials.isDetected {
            Text("Duplicate-serial detection needs jamf-cli 1.23.0 or later and a collect run — not yet available for this workspace.")
                .font(.caption)
                .foregroundStyle(Theme.Text.tertiary(contrast))
        } else if duplicateSerials.groups.isEmpty {
            Card(padding: 14) {
                HStack(spacing: 10) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.callout)
                        .foregroundStyle(Theme.Colors.ok)
                    Text("No duplicate serials detected.")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Theme.Colors.fg)
                    Spacer()
                }
            }
        } else {
            Card(padding: 0) {
                VStack(alignment: .leading, spacing: 0) {
                    HStack {
                        SectionHeader(title: L("Duplicate Serials"))
                        Spacer()
                        Pill(
                            text: duplicateSerials.affectedRecordCount == 1
                                ? L("\(duplicateSerials.affectedRecordCount) record affected")
                                : L("\(duplicateSerials.affectedRecordCount) records affected"),
                            tone: .warn
                        )
                        .countHelp(.duplicateSerials)
                    }
                    .padding(16)
                    Divider().background(Theme.Colors.hairline)
                    DuplicateSerialsTable(groups: duplicateSerials.groups)
                }
            }
        }
    }

    /// Per-device MDM command health from the scan snapshot. Independent of
    /// the `pro audit` findings table, like the duplicate-serials section.
    /// DRAFT — needs visual verification at `PageScaffold.minSupportedWidth`.
    @ViewBuilder
    private var commandHealthSection: some View {
        if commandHealth.readFailed {
            Text("Couldn't read the mdm-command-health data — its folder is not used or the file is damaged. See Settings → Logging.")
                .font(.caption).foregroundStyle(Theme.Text.tertiary(contrast))
        } else if commandHealth.isDetected {
            Card(padding: 0) {
                VStack(alignment: .leading, spacing: 0) {
                    HStack {
                        SectionHeader(title: L("Command health"))
                        Spacer()
                        if let d = commandHealth.snapshotDate {
                            let stamp = FileDisplay.date(d)
                            Mono(text: L("snapshot \(stamp)"), size: 10.5)
                        }
                    }
                    .padding(16)
                    if let line = DeviceScanCoverage.line(scanProgress?.macs) {
                        Text(line).font(.caption).foregroundStyle(Theme.Text.tertiary(contrast))
                            .padding(.horizontal, 16).padding(.bottom, 12)
                    }
                    Divider().background(Theme.Colors.hairline)
                    ForEach(commandFindings) { finding in
                        HStack(spacing: 10) {
                            Pill(text: ManagementDetail.severityValue(finding.severity),
                                 tone: finding.pillTone)
                                .frame(width: PageTableMetrics.pillColumn(
                                    ManagementDetail.findingSeverityLabels, floor: 86,
                                    glyph: differentiate), alignment: .leading)
                            Text(finding.label)
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(Theme.Colors.fg)
                            Spacer()
                            Text(finding.affectedDisplay).font(.footnote.monospacedDigit())
                                .countHelp(.commandHealth)
                            Button { selectedCommandFinding = finding } label: {
                                Image(systemName: "info.circle")
                            }
                            .buttonStyle(.plain)
                            .help("Recommendation and where to act.")
                            .popover(isPresented: Binding(
                                get: { selectedCommandFinding?.id == finding.id },
                                set: { if !$0 { selectedCommandFinding = nil } }
                            )) {
                                FindingDetailPopover(
                                    finding: finding,
                                    tone: finding.pillTone
                                )
                            }
                        }
                        .padding(.horizontal, 16).padding(.vertical, 8)
                    }
                    if !commandHealth.topFailedCommands.isEmpty {
                        Divider().background(Theme.Colors.hairline)
                        // Wraps rather than squeezing the label: the pills do not shrink, so the
                        // label lost its width and broke one letter to a line.
                        WrappingRow(spacing: 6, lineSpacing: 6) {
                            Kicker(text: L("Most failed"))
                            ForEach(commandHealth.topFailedCommands.prefix(3), id: \.name) { c in
                                Pill(text: "\(ManagementDetail.commandValue(c.name)) ×\(c.count)", tone: .warn)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(16)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var resolvedSection: some View {
        if !resolvedFindings.isEmpty {
            Card(padding: 0) {
                VStack(alignment: .leading, spacing: 0) {
                    HStack {
                        Kicker(text: L("Resolved · \(resolvedFindings.count)"), tone: .teal)
                        Spacer()
                    }
                    .padding(16)
                    .transition(.move(edge: .bottom).combined(with: .opacity))

                    Divider().background(Theme.Colors.hairline)

                    VStack(spacing: 0) {
                        ForEach(Array(resolvedFindings.enumerated()), id: \.element.id) { idx, finding in
                            HStack(spacing: 10) {
                                Image(systemName: "checkmark.circle.fill")
                                    .font(.callout.weight(.semibold))
                                    .foregroundStyle(Theme.Colors.ok)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(finding.label)
                                        .font(.footnote.weight(.semibold))
                                        .foregroundStyle(Theme.Colors.fg)
                                        .strikethrough(true, color: Theme.Colors.fgMuted)
                                    Text(finding.recommendation)
                                        .font(.caption)
                                        .foregroundStyle(Theme.Text.tertiary(contrast))
                                        .lineLimit(1)
                                }
                                Spacer()
                                Pill(text: finding.category, tone: .muted)
                                Mono(text: L("\(finding.affectedDisplay) affected"))
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 9)
                            .opacity(0.5)
                            if idx < resolvedFindings.count - 1 {
                                Divider().background(Theme.Colors.hairline)
                            }
                        }
                    }
                }
            }
            .motionSafeAnimation(
                .spring(response: 0.4, dampingFraction: 0.8), value: resolvedFindings.count)
        }
    }

    private var auditSummaryStrip: some View {
        HStack(spacing: 10) {
            CompactMetricTile(label: L("Critical"), value: "\(criticalCount)", tone: .danger)
            CompactMetricTile(label: L("Warnings"), value: "\(warningCount)", tone: .warn)
            CompactMetricTile(label: L("Findings"), value: "\(openFindingCount)", tone: .gold)
            CompactMetricTile(label: L("Categories"), value: "\(categoryCount)", tone: .teal)
        }
    }

    /// Threat-model T-11: a card for a mismatch or a manifest that does not parse, one plain line
    /// when files only lack an entry, nothing when all verify. A card for a missing entry could
    /// never clear, and a warning that never clears hides a real one.
    @ViewBuilder
    fileprivate static func integrityCard(
        _ summary: SnapshotManifest.WorkspaceVerificationSummary?, contrast: ColorSchemeContrast
    ) -> some View {
        if let summary, summary.unverified > 0 {
            if hasSecuritySensitiveFailure(summary) {
                Card(padding: 14) {
                    HStack(spacing: 12) {
                        Image(systemName: "exclamationmark.shield.fill")
                            .font(.title3)
                            .foregroundStyle(Theme.Colors.danger)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Saved files failed the integrity check")
                                .font(.callout.weight(.semibold))
                                .foregroundStyle(Theme.Colors.fg)
                            Text(integrityDetail(summary))
                                .font(.caption)
                                .foregroundStyle(Theme.Text.tertiary(contrast))
                        }
                        Spacer()
                        Pill(text: "\(summary.mismatch + summary.corrupt)", tone: .danger,
                             icon: "shield.lefthalf.filled")
                    }
                }
                .accessibilityElement(children: .combine)
            } else {
                // The normal state, with the setting on or off: some files never get an entry.
                Text("Some saved files have no checksum on record. The check covers most snapshots of a Jamf Pro collect, and none from Jamf School, Jamf Protect or Jamf Security Cloud. While Config › Output › jamf-cli Cache › “Require snapshot manifest” is on, a Jamf Pro collect records checksums, and the workbook, HTML, PDF and Jamf School reports stop when the check fails.")
                    .font(.caption)
                    .foregroundStyle(Theme.Text.tertiary(contrast))
            }
        }
    }

    /// A file that does not match its entry, or a manifest that does not parse. A file with no
    /// entry is not counted as one (threat-model T-11).
    private static func hasSecuritySensitiveFailure(
        _ summary: SnapshotManifest.WorkspaceVerificationSummary
    ) -> Bool {
        summary.mismatch > 0 || summary.corrupt > 0
    }

    private static func integrityDetail(
        _ summary: SnapshotManifest.WorkspaceVerificationSummary
    ) -> String {
        var parts: [String] = []
        if summary.absent > 0 { parts.append(L("\(summary.absent) missing manifest")) }
        if summary.corrupt > 0 { parts.append(L("\(summary.corrupt) corrupt manifest")) }
        if summary.omitted > 0 { parts.append(L("\(summary.omitted) not in the manifest")) }
        if summary.mismatch > 0 { parts.append(L("\(summary.mismatch) hash mismatch")) }
        let breakdown = parts.joined(separator: " · ")
        return L("\(breakdown). A mismatch or a corrupt manifest can mean tampering, damage or a sync collision. Investigate before trusting this data. While “Require snapshot manifest” (Config › Output › jamf-cli Cache) is on, a failed snapshot check stops the workbook, HTML, PDF and Jamf School reports; a failed check of the app's own collect records does not.")
    }

    @ViewBuilder
    private var hygieneSection: some View {
        if isLoading {
            ScreenLoadingCard(what: L("group analysis"))
        } else {
            hygieneContent
        }
    }

    private var hygieneContent: some View {
        VStack(alignment: .leading, spacing: 16) {
            if hygieneNotRead {
                UnreadSnapshotBanner(text: dataFolderRefusal.map { SourcesView.dataFolderNotUsedText($0) }
                    ?? L("The latest group analysis could not be read, so its result is not listed. Run Analyze Groups to replace it."))
            } else if unusedGroups.isEmpty {
                EmptyStateView(
                    systemImage: "wand.and.stars",
                    title: L("No unused groups identified"),
                    message: L("Run analysis to scan for redundant or empty computer groups.")
                )
                .frame(maxWidth: .infinity, minHeight: 300)
                .padding(20)
            } else {
                Card(padding: 0) {
                    VStack(alignment: .leading, spacing: 0) {
                        HStack {
                            SectionHeader(title: L("Unused Computer Groups"))
                            Spacer()
                            Pill(text: unusedGroups.count == 1 ? L("\(unusedGroups.count) group") : L("\(unusedGroups.count) groups"), tone: .warn)
                        }
                        .padding(16)

                        Divider().background(Theme.Colors.hairline)

                        let typeWidth = Self.groupTypeWidth(differentiate: differentiate)
                        let counts = Self.hygieneCountWidths()
                        Table(sortedHygiene, sortOrder: hygieneSort) {
                            TableColumn("Group Name", sortUsing: hygieneToken(.name)) { g in
                                Text(g.name).font(.footnote.weight(.semibold)).tableCellText(g.name)
                            }
                            .width(min: 160, ideal: 260)
                            TableColumn("Type", sortUsing: hygieneToken(.type)) { g in
                                groupTypePill(g.type)
                            }
                            .width(min: typeWidth, ideal: typeWidth)
                            TableColumn("ID", sortUsing: hygieneToken(.id)) { g in
                                Mono(text: g.id)
                            }
                            .width(min: counts.id, ideal: counts.id)
                            TableColumn(
                                "Members", sortUsing: hygieneToken(.members, order: .reverse)
                            ) { g in
                                groupMemberPill(g.memberCount)
                                    .spokenDash(UnusedGroup.memberPill(g.memberCount).text)
                            }
                            .width(min: counts.members, ideal: counts.members)
                            TableColumn("Why Flagged") { g in
                                Text(g.reasonLabel)
                                    .font(.footnote)
                                    .foregroundStyle(Theme.Text.tertiary(contrast))
                                    .lineLimit(2)
                                    .tableCellText(g.reasonLabel)
                            }
                            .width(min: 140, ideal: 170)
                            TableColumn("Actions") { g in
                                // The demo profile's console URL is fictional.
                                PNPButton(title: L("View"), size: .sm) {
                                    openInJamfPro(g)
                                }
                                .disabled(workspace.demoMode)
                                .help(workspace.demoMode
                                      ? L("Opening a group in Jamf Pro needs a live profile.")
                                      : L("Open this group in the Jamf Pro console."))
                            }
                            .width(min: 64, ideal: 64)
                        }
                        .pageTableHeight(
                            rows: unusedGroups.count, rowHeight: PageTableMetrics.wrappedRowHeight,
                            columns: [260, typeWidth, counts.id, counts.members, 170, 64])
                    }
                }
            }
        }
    }

    private func openInJamfPro(_ group: UnusedGroup) {
        guard !workspace.demoMode else { return }
        guard let groupID = Int(group.id) else {
            workspace.toast = Toast(
                message: L("Group `\(group.name)` has a non-numeric id (\(group.id)) — cannot build console URL."),
                style: .danger
            )
            return
        }
        let isStatic = group.type.lowercased() == "static"
        guard let url = workspace.consoleURL(forComputerGroupID: groupID, isStatic: isStatic) else {
            workspace.toast = Toast(
                message: L("Active profile has no Jamf Pro URL configured. Set one in Settings to enable console links."),
                style: .danger
            )
            return
        }
        SystemActions.open(url)
    }

    private func severityIcon(_ level: AuditSeverity?) -> some View {
        let (symbolName, color, label) = {
            switch level {
            case .critical:
                return ("octagon.fill", Theme.Colors.danger, L("Critical severity"))
            case .warning:
                return ("exclamationmark.triangle.fill", Theme.Colors.warn, L("Warning severity"))
            case .informational:
                return ("info.circle.fill", Theme.Colors.info, L("Info severity"))
            default:
                return ("questionmark.circle.fill", Theme.Colors.fgMuted, L("Unknown severity"))
            }
        }()
        return Image(systemName: symbolName)
            .foregroundStyle(color)
            .font(.system(size: 12))
            .accessibilityLabel(label)
    }

    private func groupTypePill(_ type: String) -> Pill {
        Pill(text: Self.groupTypeLabel(type), tone: type.lowercased() == "static" ? .gold : .teal)
    }

    /// A column's token as the header declares it: the first click sorts in `order`, and a
    /// count or a date opens newest or largest first.
    private func findingToken(
        _ column: FindingColumn, order: SortOrder = .forward
    ) -> TableSort<AuditFinding> {
        TableSort(column: column.rawValue, order: order)
    }

    private func hygieneToken(
        _ column: HygieneColumn, order: SortOrder = .forward
    ) -> TableSort<UnusedGroup> {
        TableSort(column: column.rawValue, order: order)
    }

    private func groupMemberPill(_ count: Int?) -> Pill {
        let pill = UnusedGroup.memberPill(count)
        return Pill(text: pill.text, tone: pill.tone)
    }

    /// The header's run line. It takes what it draws, so a preview can draw the "not read"
    /// form, which demo data never reaches.
    fileprivate static func runLine(
        tab: Int, loading: Bool, audit: Date?, auditNotRead: Bool,
        hygiene: Date?, hygieneNotRead: Bool
    ) -> Mono {
        Mono(
            text: loading ? L("Loading…") : tab == 0
                ? lastRunLabel(
                    audit, empty: auditNotRead
                        ? L("Last audit: not read") : L("Last audit: Never"))
                : lastRunLabel(
                    hygiene, empty: hygieneNotRead
                        ? L("Last analysis: not read") : L("Last analysis: Never")),
            size: 10.5
        )
    }

    private static func lastRunLabel(_ date: Date?, empty: String) -> String {
        guard let date else { return empty }
        return L("Last run: \(FileDisplay.date(date))")
    }

    private func copyGroupIDs() {
        let ids = unusedGroups.map(\.id).joined(separator: "\n")
        SystemActions.copyToClipboard(ids)
    }

    private func copyAllGroups() {
        let rows = sortedHygiene.map { "\($0.id)\t\($0.name)" }.joined(separator: "\n")
        SystemActions.copyToClipboard(rows)
    }

    @MainActor
    private func exportFindings() async {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = ExportNaming.filename(
            kind: "audit-findings", profile: workspace.profile, ext: "csv"
        )
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.canCreateDirectories = true
        // The save panel is the user's explicit, per-action consent for this
        // exact path — no additional allow-list gate. (The old gate silently
        // rejected anything outside Documents/Downloads/Desktop, which is why
        // "Export Findings" appeared to do nothing on network shares and
        // custom folders.)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try AuditFinding.csv(findings).write(to: url, atomically: true, encoding: .utf8)
        } catch {
            exportError = L("Could not write \(url.lastPathComponent): \(error.localizedDescription)")
            showExportError = true
        }
    }

    /// Rises once per completed collect of this profile, so Group Hygiene and the findings
    /// read the new data without a tab switch; another profile's collect, or each part of a
    /// split one, would blank the screen to its loading card for nothing.
    private var loadKey: String {
        let collects = workspace.completedCollects[workspace.profile] ?? 0
        return "\(workspace.demoMode)|\(workspace.profile)|\(collects)"
    }
    private var isLoading: Bool { loadedKey != loadKey }

    /// The cached reader drops a file that does not read, so an empty list asks the folder:
    /// a kind with a file is "not read", never "Never".
    nonisolated static func heldSnapshots(
        _ profile: String
    ) -> (audit: Bool, platform: Bool, hygiene: Bool, refused: WorkspacePaths.DataDirRefusal?) {
        let dataDir: URL
        switch WorkspacePaths.dataDirOrRefusal(for: profile, category: .ui) {
        case .success(let dir)?: dataDir = dir
        // A refused folder is every list unread, never one that holds nothing.
        case .failure(let refused)?: return (true, true, true, refused)
        case nil: return (false, false, false, nil)
        }
        func holds(_ kind: String) -> Bool {
            FileManager.holdsSnapshot(in: dataDir.appendingPathComponent(kind, isDirectory: true))
        }
        return (
            holds("audit"), holds(ReportEngine.platformAuditKind), holds("group-tools-analyze"), nil)
    }

    /// The mobile findings and their scope note, which read the saved scope: also read again
    /// when a save or a collect may have moved it (`savedScopeLoadKey`), without the loading
    /// card the reload of every other part brings.
    private func loadMobileFindings(profile: String) async {
        // This read sees every scope change asked for so far; one asked for during it is kept.
        _ = scopeReloads.take()
        let ticket = mobileReads.begin()
        let staleDays = workspace.configState.staleRule.days
        guard let mobile = await ScreenLoad.paint(
            stillCurrent: {
                profile == workspace.profile && !workspace.demoMode && mobileReads.isLatest(ticket)
            },
            read: {
                mobileDevicesFindings(
                    profile: profile, staleDays: staleDays, now: Date(),
                    scope: FleetScope.load(profile: profile))
            }
        ) else { return }
        mobileFindingList = mobile.findings
        mobileScopeNote = mobile.scopeNote
        mobileListUnreadable = mobile.listUnreadable
    }

    private func loadCached() async {
        let key = loadKey
        let ticket = cachedReads.begin()
        if workspace.demoMode {
            // The demo's own findings, groups and run dates. The dates replace a
            // live run's, which otherwise stayed on the header through the demo.
            findings = DemoData.auditFindings
            unusedGroups = DemoData.unusedGroups
            lastAuditDate = DemoData.auditRunDate
            lastHygieneDate = DemoData.groupAnalysisRunDate
            newFindingKeys = []
            resolvedFindings = []
            platformChecksNotRead = false
            auditNotRead = false
            hygieneNotRead = false
            dataFolderRefusal = nil
            platformStamp = nil
            integritySummary = nil
            duplicateSerials = DemoData.duplicateSerialsSnapshot
            commandHealth = .empty
            scanProgress = nil
            commandFindings = []
            contactGapList = []
            managementCard = DemoData.managementCard
            serverHealth = DemoData.serverHealth
            deploymentCard = DemoData.deploymentHealth
            managementSettings = DemoData.managementSettings
            configUnreadable = false
            mobileFindingList = DemoData.mobileAuditFindings(scope: workspace.demoFleetScope)
            mobileListUnreadable = false
            let demoFleet = DemoData.scoped(workspace.demoFleetScope)
            mobileScopeNote = FleetScopeNote.mobileList(
                leftOut: demoFleet.mobileLeftOut, unknown: demoFleet.mobileUnknown,
                scope: workspace.demoFleetScope)
            findingsLoadedKey = key
            loadedKey = key
            return
        }

        loadedKey = nil
        findingsLoadedKey = nil
        integritySummary = nil
        findings = []
        unusedGroups = []
        lastAuditDate = nil
        lastHygieneDate = nil
        newFindingKeys = []
        resolvedFindings = []
        platformChecksNotRead = false
        auditNotRead = false
        hygieneNotRead = false
        dataFolderRefusal = nil
        platformStamp = nil
        duplicateSerials = .empty
        commandHealth = .empty
        scanProgress = nil
        contactGapList = []
        managementCard = nil
        serverHealth = nil
        deploymentCard = nil
        managementSettings = nil
        configUnreadable = false
        mobileFindingList = []
        mobileScopeNote = nil
        mobileListUnreadable = false
        hasPreviousAudit = false
        let loadProfile = workspace.profile
        // A switch cancels this task but not its awaits, and a later load can finish first: drop
        // what arrives for the old profile or from a load that a newer one replaced.
        func superseded() -> Bool {
            Task.isCancelled || loadProfile != workspace.profile || workspace.demoMode
                || !cachedReads.isLatest(ticket)
        }
        guard let integrity = await ScreenLoad.paint(
            stillCurrent: { !superseded() },
            read: { (DuplicateSerialService.load(profile: loadProfile),
                     MDMCommandHealthService.load(profile: loadProfile),
                     DeviceScanPasses.roundProgress(profile: loadProfile)) }
        ) else { return }
        duplicateSerials = integrity.0
        commandHealth = integrity.1
        scanProgress = integrity.2

        let decoder = JSONDecoder()
        let auditSnapshots = await bridge.cachedJSONSnapshots(profile: loadProfile, type: "audit", limit: 2)
        guard !superseded() else { return }
        let platformSource = await Task.detached(priority: .userInitiated) {
            AuditRows.platformSource(
                read: ConfigLoader.read(profile: loadProfile), workspace: loadProfile)
        }.value
        let platformSnapshots = platformSource == .snapshot
            ? await bridge.cachedJSONSnapshots(
                profile: loadProfile, type: ReportEngine.platformAuditKind, limit: 2)
            : []
        guard !superseded() else { return }
        func decodedFindings(_ snapshot: CLIBridge.CachedJSONSnapshot?) -> [AuditFinding]? {
            snapshot.flatMap { try? decoder.decode(
                [AuditFinding].self, from: $0.data.unwrappingResults) }
        }
        // nil: the Platform checks belong here but were not read or are turned off, which is
        // not "no findings". Only the unread case is the reader's to explain.
        let platformNow = AuditRows.platformFindings(platformSource) {
            decodedFindings(platformSnapshots.first)
        }
        // The saved date and any later failed run, so an old snapshot is not read as current.
        // `.distantPast` is the cached reader's "could not date it", not a date to show.
        let platformDate = platformNow == nil ? nil
            : platformSnapshots.first.map(\.modified).flatMap { $0 == .distantPast ? nil : $0 }
        let stamp = await Task.detached(priority: .userInitiated) {
            (try? WorkspacePaths.dataDir(for: loadProfile)).flatMap {
                AuditRows.platformStamp(dataDir: $0, snapshot: platformDate)
            }
        }.value
        // Whether each folder holds a file, for the "not read" states: asked off the main
        // thread through the screens' loader, which drops what a superseded load asked for.
        guard let held = await ScreenLoad.paint(
            stillCurrent: { !superseded() },
            read: { Self.heldSnapshots(loadProfile) }
        ) else { return }
        // A switch cancels this task but not its awaits: a stale load must not set the flags.
        guard !superseded() else { return }
        dataFolderRefusal = held.refused
        let scanned = commandHealth.isDetected
        var failedCommandTotal: Int?
        if let current = auditSnapshots.first,
           case .rows(let decodedAll) = AuditRows.newest(current.data, of: AuditFinding.self) {
            let split = withoutSupersededRows(decodedAll, commandHealthDetected: scanned)
            let decoded = split.shown
            failedCommandTotal = split.failedCommandTotal
            findings = AuditRows.merged(decoded, platform: platformNow ?? [])
            platformChecksNotRead = [.snapshot, .unknown].contains(platformSource)
                && platformNow == nil
            platformStamp = stamp
            lastAuditDate = current.modified

            var previous: [AuditFinding]?
            if let previousSnapshot = auditSnapshots.dropFirst().first {
                do {
                    let previousAll = try decoder.decode(
                        [AuditFinding].self, from: previousSnapshot.data.unwrappingResults)
                    previous = withoutSupersededRows(
                        previousAll, commandHealthDetected: scanned).shown
                    hasPreviousAudit = true
                } catch {
                    AppLogger.ui.warning(
                        "AuditView: previous snapshot decode failed — \(error, privacy: .private)"
                    )
                    // newFindingKeys and resolvedFindings are already reset above;
                    // leave them empty rather than misreporting all current findings as new.
                }
            }
            let drift = AuditRows.drift(
                audit: decoded, before: previous, platform: platformNow,
                platformBefore: decodedFindings(platformSnapshots.dropFirst().first))
            newFindingKeys = drift.new
            resolvedFindings = drift.resolved
        } else if auditSnapshots.first != nil || held.audit {
            // There and not a list (`null`, say), or not readable at all: not "Never", and no
            // drift against the older audit. The Platform checks read above still belong on screen.
            auditNotRead = true
            AppLogger.ui.warning("AuditView: newest audit snapshot is not a readable list")
            findings = AuditRows.merged([], platform: platformNow ?? [])
            platformChecksNotRead = [.snapshot, .unknown].contains(platformSource)
                && platformNow == nil
            platformStamp = stamp
            // Not read, so there is no run to date; the header says so.
            lastAuditDate = nil
        } else {
            // No audit at all: the Platform checks read above still show, and their unread
            // file still gets its notice.
            findings = AuditRows.merged([], platform: platformNow ?? [])
            platformStamp = stamp
            platformChecksNotRead = [.snapshot, .unknown].contains(platformSource)
                && platformNow == nil && held.platform
        }

        commandFindings = commandHealthFindings(
            commandHealth, failedCommandTotal: failedCommandTotal)
        findingsLoadedKey = key
        // After the findings: the scan reads every snapshot folder and its card can fill in.
        await loadIntegritySummary(stillCurrent: { !superseded() })
        guard !superseded() else { return }
        let profile = loadProfile
        let inventory = await Task.detached(priority: .userInitiated) {
            DeviceInventoryService.load(profile: profile, demoMode: false)
        }.value
        guard !superseded() else { return }
        contactGapList = auditContactGapFindings(inventory)
        let warningDays = max(Int(workspace.configState.certWarningDays)
                              ?? ManagementHealth.defaultWarningDays, 1)
        let hasJamfPro = workspace.environmentProducts.has(.jamfPro)
        let diskLevels = workspace.configState.diskLevels
        let (maxAge, optIn, unreadable) = await Task.detached(priority: .userInitiated) {
            let (config, unreadable) = ConfigLoader.read(profile: profile)
            // The reports' cache-age rule, so the cards mark an aged value "as of" as they do.
            return (
                ReportConfig.cacheAgeHours(config),
                SharedConfigPin.collectOptIn(
                    configured: config?.jamfCli?.collectOptIn, profile: profile),
                unreadable)
        }.value
        guard !superseded() else { return }
        configUnreadable = unreadable
        let card = await Task.detached(priority: .userInitiated) {
            ManagementCard.load(
                profile: profile, inventory: inventory, warningDays: warningDays,
                diskLevels: diskLevels, hasJamfPro: hasJamfPro, maxCacheAgeHours: maxAge)
        }.value
        guard !superseded() else { return }
        managementCard = card
        let health = await Task.detached(priority: .userInitiated) {
            (try? WorkspacePaths.dataDir(for: profile)).map {
                ServerHealth.load(
                    dataDir: $0, warningDays: warningDays, optIn: optIn, maxAgeHours: maxAge)
            }
        }.value
        guard !superseded() else { return }
        serverHealth = health
        if let card = await ScreenLoad.paint(
            stillCurrent: { !superseded() },
            read: { DeploymentHealthCard.load(profile: profile) }
        ) { deploymentCard = card }
        if let settings = await ScreenLoad.paint(
            stillCurrent: { !superseded() },
            read: { () -> ManagementSettings? in
                guard let dataDir = try? WorkspacePaths.dataDir(for: profile) else { return nil }
                return ManagementSettings.load(dataDir: dataDir, maxCacheAgeHours: maxAge)
            }
        ) { managementSettings = settings }
        await loadMobileFindings(profile: profile)
        let hygieneSnapshots = await bridge.cachedJSONSnapshots(
            profile: loadProfile,
            type: "group-tools-analyze",
            limit: 1
        )
        guard !superseded() else { return }
        if let latestHygiene = hygieneSnapshots.first,
           case .rows(let decoded) = AuditRows.newest(latestHygiene.data, of: UnusedGroup.self) {
            let groupsSnapshots = await bridge.cachedJSONSnapshots(
                profile: loadProfile,
                type: "groups",
                limit: 1
            )
            guard !superseded() else { return }
            unusedGroups = UnusedGroup.merging(decoded, withGroupCounts: groupsSnapshots.first?.data)
            lastHygieneDate = latestHygiene.modified
        } else {
            // Asked again after the read: a file that landed since `held`, and that the read
            // rejected, is "not read", not "Never".
            guard let heldAfter = await ScreenLoad.paint(
                stillCurrent: { !superseded() },
                read: { Self.heldSnapshots(loadProfile) }
            ) else { return }
            if hygieneSnapshots.first != nil || heldAfter.hygiene {
                hygieneNotRead = true
                AppLogger.ui.warning("AuditView: newest group analysis is not a readable list")
                lastHygieneDate = nil
            }
        }
        loadedKey = key
        if scopeReloads.take() { await loadMobileFindings(profile: profile) }
    }

    /// PR-10 / threat-model T-11: scan the workspace's jamf-cli-data/<type>
    /// dirs and aggregate per-snapshot verification results so the
    /// integrity card can say what did not verify. Daily summaries are scanned too; the app
    /// writes no manifest for them, so they count as missing one.
    private func loadIntegritySummary(stillCurrent: () -> Bool) async {
        let profile = workspace.profile
        guard let dataDir = try? WorkspacePaths.dataDir(for: profile) else {
            if stillCurrent() { integritySummary = nil }
            return
        }
        let summariesDir = try? WorkspacePaths.summariesDir(for: profile)
        // Also scan <state-dir>/*.last files. StateFileStore rewrites their manifest on every
        // recordRun, so a .last changed on its own reads as .mismatch.
        let stateDir = try? WorkspacePaths.stateDir(for: profile)
        let summary = await Task.detached(priority: .userInitiated) {
            var s = SnapshotManifest.scanWorkspace(dataDir: dataDir)
            if let summariesDir {
                s = s + SnapshotManifest.scanFlatDir(summariesDir)
            }
            if let stateDir {
                s = s + SnapshotManifest.scanStateDir(stateDir)
            }
            return s
        }.value
        // The caller's ticket: a switch, a cancel or a newer load drops this scan's result.
        guard stillCurrent() else { return }
        integritySummary = summary
    }

    /// Called when a Refresh has decided, whether or not it started a run. Tests wait on it.
    static var refreshDecided: (() -> Void)?

    /// The load reads config.yaml again, so a mended data folder unblocks the run. The run is for
    /// the workspace the Refresh was asked in. A newer load of it, as a collect ending brings,
    /// does not cancel the run; that load may not have read the folder yet, so it is read here,
    /// and stored, since the run functions ask the stored refusal.
    private func reloadThenRun(_ run: @escaping @MainActor () -> Void) {
        let asked = workspace.profile
        Task {
            defer { Self.refreshDecided?() }
            await loadCached()
            let refused = await Task.detached { Self.heldSnapshots(asked).refused }.value
            guard workspace.profile == asked else { return }
            dataFolderRefusal = refused
            guard refused == nil else { return }
            run()
        }
    }

    private func runAudit() {
        // ⌘R reaches here as well as the (disabled) button; jamf-cli must never run
        // against the fictional demo profile. A refused data folder would save nothing.
        guard !workspace.demoMode, dataFolderRefusal == nil, !isRunningAudit else { return }
        isRunningAudit = true
        workspace.globalStatus = "audit · \(workspace.profile)"
        Task {
            let profile = workspace.profile
            // Late-arriving onLine callbacks would otherwise overwrite the
            // post-await `globalStatus = nil` and leave a stale status line.
            // Guarding on `isRunningAudit` makes the running flag the single
            // source of truth for "show CLI output."
            let code: Int32
            do {
                code = try await bridge.audit(profile: profile, category: nil) { line in
                    Task { @MainActor in
                        guard self.isRunningAudit else { return }
                        workspace.globalStatus = line.text
                    }
                }
            } catch {
                isRunningAudit = false
                workspace.globalStatus = nil
                workspace.toast = Toast(message: L("Audit failed · \(error.localizedDescription)"), style: .danger)
                return
            }
            isRunningAudit = false
            workspace.globalStatus = nil
            if code == 0 {
                workspace.toast = Toast(message: L("Instance Health Audit completed"), style: .success)
                await loadCached()
            } else {
                workspace.toast = Toast(
                    message: CLIBridge.explainExit(code, operation: L("Instance Health Audit")),
                    style: .danger)
            }
        }
    }

    private func runHygiene() {
        guard !workspace.demoMode, dataFolderRefusal == nil, !isRunningHygiene else { return }
        isRunningHygiene = true
        workspace.globalStatus = "group-tools analyze · \(workspace.profile)"
        Task {
            let profile = workspace.profile
            let code: Int32
            do {
                code = try await bridge.groupHygiene(profile: profile) { line in
                    Task { @MainActor in
                        guard self.isRunningHygiene else { return }
                        workspace.globalStatus = line.text
                    }
                }
            } catch {
                isRunningHygiene = false
                workspace.globalStatus = nil
                workspace.toast = Toast(message: L("Analysis failed · \(error.localizedDescription)"), style: .danger)
                return
            }
            isRunningHygiene = false
            workspace.globalStatus = nil
            if code == 0 {
                workspace.toast = Toast(message: L("Group Hygiene analysis completed"), style: .success)
                await loadCached()
            } else {
                workspace.toast = Toast(
                    message: CLIBridge.explainExit(code, operation: L("Group hygiene analysis")),
                    style: .danger)
            }
        }
    }
}

private struct CompactMetricTile: View {
    let label: String
    let value: String
    let tone: Pill.Tone

    // WCAG 1.4.4: Dynamic Type scaling for KPI numerals
    @ScaledMetric(relativeTo: .title) private var metricSize: CGFloat = 24

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                // One word ("KATEGORIEN") wider than a quarter-width tile broke mid-word;
                // it shrinks to fit instead.
                Kicker(text: label, isHeading: false)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                Text(value)
                    .font(Theme.Fonts.serif(metricSize, weight: .bold))
                    .foregroundStyle(Theme.Colors.fg)
                    .monospacedDigit()
            }
            Spacer(minLength: 0)
            // The tile's label names the status ("Warnings", "Errors"); the mark repeats it.
            StatusMark(tone: tone, diameter: 8)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.Colors.winBG2)
        .overlay(
            RoundedRectangle(cornerRadius: Theme.Metrics.cardRadius, style: .continuous)
                .strokeBorder(Theme.Colors.hairlineStrong, lineWidth: 0.5)
        )
        .clipShape(RoundedRectangle(cornerRadius: Theme.Metrics.cardRadius, style: .continuous))
    }
}

private struct AffectedBar: View {
    let value: Int
    let maxValue: Int
    let tone: Pill.Tone
    /// When set, replaces the numeric label (bar width still reflects `value`).
    var displayText: String? = nil

    private var fraction: CGFloat {
        guard maxValue > 0 else { return 0 }
        return min(max(CGFloat(value) / CGFloat(maxValue), 0), 1)
    }

    private var fillColor: Color {
        switch tone {
        case .danger: Theme.Colors.danger.opacity(0.55)
        case .warn:   Theme.Colors.warn.opacity(0.55)
        default:      toneColor(tone).opacity(0.45)
        }
    }

    var body: some View {
        ZStack(alignment: .leading) {
            RoundedRectangle(cornerRadius: 3, style: .continuous)
                .fill(Color.white.opacity(0.06))
                .frame(width: 80, height: 16)
            RoundedRectangle(cornerRadius: 3, style: .continuous)
                .fill(fillColor)
                .frame(width: value == 0 ? 0 : max(4, 80 * fraction), height: 16)
            Text(displayText ?? "\(value)")
                // Pinned: fixed 80×16 gauge — the numeral must not scale
                // with Dynamic Type or it clips the bar.
                .font(.custom("IBM Plex Mono", size: 11).weight(.semibold))
                .foregroundStyle(Theme.Colors.fg)
                .frame(width: 80, height: 16)
        }
        .frame(width: 80, height: 16)
    }
}

struct FindingDetailPopover: View {
    let finding: AuditFinding
    let tone: Pill.Tone
    @Environment(WorkspaceStore.self) private var workspace
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(finding.label)
                        .font(.headline)
                        .foregroundStyle(Theme.Colors.fg)
                    HStack(spacing: 6) {
                        Pill(text: ManagementDetail.severityValue(finding.severity), tone: tone)
                        Pill(text: finding.category, tone: .muted)
                        Mono(text: L("\(finding.affectedDisplay) affected"))
                    }
                }
                Spacer()
            }

            Divider().background(Theme.Colors.hairline)

            VStack(alignment: .leading, spacing: 6) {
                Kicker(text: L("Recommendation"))
                Text(finding.recommendation)
                    .font(.footnote)
                    .foregroundStyle(Theme.Colors.fg2)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }

            if !finding.devices.isEmpty { deviceList }

            // `pro audit` returns counts, not device lists — "take action"
            // means routing to the screen that holds the underlying records.
            VStack(alignment: .leading, spacing: 6) {
                Kicker(text: L("Take action"))
                HStack(spacing: 8) {
                    if let destination = auditActionDestination(for: finding) {
                        PNPButton(title: destination.label, icon: "arrow.right", size: .sm) {
                            dismiss()
                            if let query = auditActionQuery(
                                for: finding, isSchool: workspace.isSchoolWorkspace) {
                                query.open()
                            } else {
                                NotificationCenter.default.post(
                                    name: .navigateToTab, object: nil,
                                    userInfo: ["tab": destination.tab.rawValue])
                            }
                        }
                        .help("Open the screen with the records behind this finding.")
                    }
                    PNPButton(title: L("Generated reports"), icon: "doc.text", size: .sm) {
                        dismiss()
                        NotificationCenter.default.post(
                            name: .navigateToTab,
                            object: nil,
                            userInfo: ["tab": Tab.reports.rawValue]
                        )
                    }
                    .help("Open recent reports for the per-device detail.")
                }
            }

            HStack {
                Spacer()
                PNPButton(title: L("Copy"), icon: "doc.on.doc", size: .sm) {
                    let text = "[\(finding.severity)] \(finding.label)\n\(finding.category)\n\(finding.recommendation)"
                    SystemActions.copyToClipboard(text)
                }
            }
        }
        .padding(16)
        .frame(width: 360)
        .background(Theme.Colors.winBG)
    }

    /// The Macs of a finding the app computed itself, in a scroll area so a long list does
    /// not stretch the popover.
    private var deviceList: some View {
        VStack(alignment: .leading, spacing: 6) {
            Kicker(text: "\(finding.deviceNoun) (\(finding.devices.count + finding.moreDevices))")
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    // Offsets, not names: two unnamed devices with no serial read the same.
                    ForEach(Array(finding.devices.enumerated()), id: \.offset) { _, device in
                        Text(device)
                            .font(.footnote)
                            .foregroundStyle(Theme.Colors.fg2)
                    }
                    if finding.moreDevices > 0 {
                        Text(L("and \(finding.moreDevices) more, in Mobile Devices"))
                            .font(.footnote)
                            .foregroundStyle(Theme.Colors.fg2)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 140)
        }
    }
}

extension Array where Element == AuditFinding {
    /// Findings that need a look (anything not OK): one unit. The summary tile used to add up
    /// each finding's `affected`, which counts commands, policies, groups and devices alike.
    var openCount: Int { filter { $0.level != .passing }.count }
}

/// `pro audit`'s "Failed MDM commands" check counts every command in Jamf Pro's history with
/// an Error status and grades it CRITICAL above 100. The per-device scan counts the devices
/// with a failure and grades it WARNING. Both rows for one condition, in two units and two
/// severities, disagreed, so once a scan exists the audit row is dropped from the findings
/// table and its count moves into the scan's finding (`commandHealthFindings`).
///
/// - Returns: the findings to show, and the dropped row's command count (nil when no row was
///   dropped). Without a scan nothing is dropped.
func withoutSupersededRows(
    _ findings: [AuditFinding], commandHealthDetected: Bool
) -> (shown: [AuditFinding], failedCommandTotal: Int?) {
    guard commandHealthDetected else { return (findings, nil) }
    func isFailedCommands(_ finding: AuditFinding) -> Bool {
        finding.name.trimmingCharacters(in: .whitespaces).lowercased() == "failed mdm commands"
    }
    let total = findings.first(where: isFailedCommands)?.affected
    return (findings.filter { !isFailedCommands($0) }, total)
}

/// The two "Command health" findings, derived from the per-device scan snapshot
/// rather than `pro audit`. OK when the fleet is clean, WARNING otherwise, so
/// they sort like every other finding. `failedCommandTotal` is the command count of the
/// `pro audit` row this replaces (`withoutSupersededRows`). Internal for tests.
func commandHealthFindings(
    _ snapshot: MDMCommandHealthService.Snapshot, failedCommandTotal: Int? = nil
) -> [AuditFinding] {
    guard snapshot.isDetected else { return [] }
    let failed = snapshot.devicesWithFailures.count
    let stale = snapshot.devicesWithStalePending.count
    let staleDays = DeviceScanBuilders.pendingAgeThresholdDays
    let commandNote = failedCommandTotal.map {
        ($0 == 1 ? L("Jamf Pro holds \($0) failed command in total, across these devices and any no longer enrolled. ") : L("Jamf Pro holds \($0) failed commands in total, across these devices and any no longer enrolled. "))
    } ?? ""
    let failedRecommendation = commandNote
        + L("Open the device's Jamf Pro record → Management → Management Commands, read the failure text, then clear the failed command there. The app never flushes commands.")
    let staleRecommendation = L("A command pending this long usually means the Mac is offline or its APNs channel is broken. Check last contact, then Management → Management Commands.")
    return [
        AuditFinding(
            name: L("Devices with failed MDM commands"),
            affected: failed,
            category: "Command health",
            recommendation: failedRecommendation,
            severity: failed > 0 ? "WARNING" : "OK"
        ),
        AuditFinding(
            name: L("MDM commands pending more than \(staleDays) days"),
            affected: stale,
            category: "Command health",
            recommendation: staleRecommendation,
            severity: stale > 0 ? "WARNING" : "OK"
        ),
    ]
}

// MARK: - AI insight input

extension FleetInsightInput {
    /// The Audit insight: `pro audit` findings by severity and category, and what changed
    /// since the previous audit. `drift` is nil when there was no previous audit to compare,
    /// which is not the same as nothing having changed. Only counts, check names, categories
    /// and the severity buckets go out: a finding's recommendation, and any `detail` or
    /// `resource` text beside it, can name policies, computers or users and stays behind.
    /// Resolved findings are counted, not named: next to the open ones the on-device model
    /// read a named one as still open. Nil when there are no findings.
    ///
    /// `mobile` is the Audit's Mobile Devices card (mobile spec 5): each finding by name with
    /// its device count; a finding no device shows is left out.
    static func audit(
        findings: [AuditFinding],
        drift: (newKeys: Set<String>, resolved: [AuditFinding])?,
        mobile: [(name: String, devices: Int)]
    ) -> FleetInsightInput? {
        let mobileFacts = mobile.filter { $0.devices > 0 }.map {
            Fact(label: L("\($0.name) (mobile devices)"), value: .count($0.devices), prior: nil,
                 polarity: .lowerIsBetter)
        }
        guard !findings.isEmpty || !mobileFacts.isEmpty else { return nil }
        let open = findings.filter { AuditSeverity($0.severity) != .passing }
        let isNew = { (finding: AuditFinding) in drift?.newKeys.contains(finding.driftKey) == true }
        var facts = auditSeverityFacts(findings)
        // A passing check that appears or goes missing is no change in risk, so neither counts.
        let resolved = (drift?.resolved ?? []).filter { AuditSeverity($0.severity) != .passing }
        if drift != nil {
            facts.append(Fact(label: L("Findings new since the previous audit"),
                              value: .count(open.filter(isNew).count), prior: nil,
                              polarity: .lowerIsBetter))
            facts.append(Fact(label: L("Findings resolved since the previous audit"),
                              value: .count(resolved.count), prior: nil,
                              polarity: .higherIsBetter))
        }
        if let categories = auditCategoryFact(open) { facts.append(categories) }
        let listed = Array(open.sorted(by: auditIsMoreUrgent).prefix(maxListedAuditFindings))
        facts += listed.map { auditFindingFact($0, isNew: isNew($0)) }
        facts += mobileFacts
        var notes = [L("A finding's count is the objects it affects, as its check name says (devices, policies, ...). Counts of different checks do not add up.")]
        if open.count > listed.count {
            notes.append(L("\(open.count - listed.count) lower-priority findings are not listed."))
        }
        if drift == nil {
            notes.append(L("No previous audit was available, so what changed is unknown."))
            notes.append(noEarlierDataNote)
        }
        return FleetInsightInput(
            title: L("Audit insight"),
            focus: L("which categories to work first, and what changed since the previous audit."),
            facts: facts, notes: notes)
    }

    /// The Mobile Devices card's findings by name, re-read from `MobileFinding` so the name is
    /// in the language of the caller (the insight's English scope), never the screen's.
    static func mobileAuditCounts(
        _ findings: [AuditFinding], staleDays: Int
    ) -> [(name: String, devices: Int)] {
        findings.compactMap { finding in
            finding.mobileFilter.flatMap(MobileFinding.init(rawValue:))
                .map { ($0.name(staleDays: staleDays), finding.affected) }
        }
    }

    private static let maxListedAuditFindings = 10
    private static let maxAuditCategories = 5

    private static func auditSeverityFacts(_ findings: [AuditFinding]) -> [Fact] {
        let counts = Dictionary(grouping: findings) { AuditSeverity($0.severity) }
            .mapValues(\.count)
        var facts = [Fact(label: L("Critical findings"), value: .count(counts[.critical] ?? 0),
                          prior: nil, polarity: .lowerIsBetter),
                     Fact(label: L("Warning findings"), value: .count(counts[.warning] ?? 0),
                          prior: nil, polarity: .lowerIsBetter)]
        if let informational = counts[.informational] {
            facts.append(Fact(label: L("Informational findings"), value: .count(informational),
                              prior: nil, polarity: .lowerIsBetter))
        }
        if let passing = counts[.passing] {
            facts.append(Fact(label: L("Checks passing"), value: .count(passing), prior: nil,
                              polarity: .higherIsBetter))
        }
        return facts
    }

    /// One line ranking the categories with an open finding: the one with the most critical
    /// findings first, then the most warnings. A line of its own per category made the
    /// on-device model restate each as a finding.
    private static func auditCategoryFact(_ open: [AuditFinding]) -> Fact? {
        let groups = Dictionary(grouping: open) { $0.insightCategory.lowercased() }.values
        let tallies = groups.map { rows -> (name: String, counts: [Int]) in
            let bySeverity = Dictionary(grouping: rows) { AuditSeverity($0.severity) }
            return (rows[0].insightCategory,
                    [AuditSeverity.critical, .warning, .informational].map {
                        bySeverity[$0]?.count ?? 0
                    })
        }
        let ranked = tallies.sorted {
            $0.counts != $1.counts ? $0.counts.lexicographicallyPrecedes($1.counts, by: >)
                : $0.name < $1.name
        }.prefix(maxAuditCategories)
        guard !ranked.isEmpty else { return nil }
        let words = [("critical", "critical"), ("warning", "warnings"),
                     ("informational", "informational")]
        let entries = ranked.map { tally in
            let parts = zip(tally.counts, words).filter { $0.0 > 0 }
                .map { "\($0.0) \($0.0 == 1 ? $0.1.0 : $0.1.1)" }
            return "\(tally.name) (\(parts.joined(separator: ", ")))"
        }
        // Whole categories while they fit the field; a first one too long alone is cut.
        var text = entries[0]
        for entry in entries.dropFirst() {
            guard text.count + 2 + entry.count <= FleetInsightInput.fieldLimit else { break }
            text += "; " + entry
        }
        return Fact(label: L("Categories to work first, in order"), value: .text(text),
                    prior: nil, polarity: .neutral)
    }

    /// `pro audit` reports 0 affected when it has no per-device breakdown, so for a finding
    /// that is not passing a 0 is "not reported", never "nothing affected".
    private static func auditFindingFact(_ finding: AuditFinding, isNew: Bool) -> Fact {
        let marker = isNew ? L(", this finding is new since the previous audit") : ""
        let label = "\(finding.label) (\(finding.insightCategory), "
            + "\(AuditSeverity(finding.severity).word)\(marker))"
        return Fact(label: label,
                    value: finding.affected > 0 ? .count(finding.affected)
                        : .text(L("count not reported")),
                    prior: nil, polarity: .lowerIsBetter)
    }

    private static func auditIsMoreUrgent(_ a: AuditFinding, _ b: AuditFinding) -> Bool {
        let (left, right) = (AuditSeverity(a.severity), AuditSeverity(b.severity))
        if left != right { return left < right }
        if a.affected != b.affected { return a.affected > b.affected }
        return (a.name, a.category) < (b.name, b.category)
    }
}

/// The severity buckets the insight speaks in. The snapshot's own severity text is free
/// text, so it is mapped to one of these words and never sent itself.
enum AuditSeverity: Int, Comparable {
    case critical, warning, informational, passing

    init(_ raw: String) {
        self = Self(known: raw) ?? .informational
    }

    /// nil for text that is none of the four words `pro audit` prints; a sort leaves it absent
    /// instead of ranking it as Info.
    init?(known raw: String) {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() {
        case "CRITICAL": self = .critical
        case "WARNING": self = .warning
        case "INFO": self = .informational
        case "OK": self = .passing
        default: return nil
        }
    }

    var word: String {
        switch self {
        case .critical: "critical"
        case .warning: "warning"
        case .informational: "informational"
        case .passing: "passing"
        }
    }

    static func < (left: Self, right: Self) -> Bool { left.rawValue < right.rawValue }

    /// The pill's tone: danger and warning for those two, teal for the rest.
    var pillTone: Pill.Tone {
        switch self {
        case .critical: .danger
        case .warning: .warn
        case .informational, .passing: .teal
        }
    }
}

extension AuditFinding {
    /// The severity as one of the words `pro audit` prints, read from trimmed text in any case;
    /// nil for anything else. The cap, the counts, the pill, the icon and the sort all read it
    /// here, so no two of them disagree about one finding.
    var level: AuditSeverity? { AuditSeverity(known: severity) }

    var pillTone: Pill.Tone { level?.pillTone ?? .teal }
}

private extension AuditFinding {
    var insightCategory: String {
        let trimmed = category.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "uncategorized" : trimmed
    }
}

/// The Audit screen's Contact gap findings for the live inventory, judged at the Macs' collect
/// date as the Devices list they open is.
func auditContactGapFindings(_ inventory: DeviceInventorySnapshot) -> [AuditFinding] {
    contactGapFindings(inventory, now: (inventory.judging ?? .now(Date())).day)
}

/// The devices behind a finding the app computes: a mobile finding's devices, or the Macs with a
/// contact gap (every gap kind, so no count is carried; counted over the whole inventory, so the
/// list keeps unmanaged Macs in). Nil for jamf-cli's counts.
func auditActionQuery(for finding: AuditFinding, isSchool: Bool) -> DeviceQuery? {
    if let mobile = finding.mobileFilter.flatMap(MobileFinding.init(rawValue:)) {
        return mobile.query(shown: finding.affected, isSchool: isSchool)
    }
    guard finding.category.lowercased() == "contact gap" else { return nil }
    return DeviceQuery(
        platforms: [.macOS], predicates: [.reason(.contactGap)], listsWholeFleet: true)
}

/// Maps a finding to the screen that can show its underlying records. The app's own findings
/// go by their English category, since their names are translated; jamf-cli's go by name
/// first, category as fallback. Internal (not private) for tests.
func auditActionDestination(for finding: AuditFinding) -> (label: String, tab: Tab)? {
    switch finding.category {
    case MobileFinding.category, "Command health", "Contact gap": return (L("Devices"), .devices)
    default: break
    }
    let name = finding.name.lowercased()
    if name.contains("unencrypted") || name.contains("filevault")
        || name.contains("gatekeeper") || name.contains("sip")
        || name.contains("firewall") {
        return (L("Security Posture"), .securityPosture)
    }
    if name.contains("stale") || name.contains("check-in") {
        return (L("Offline Outreach"), .outreach)
    }
    if name.contains("patch") { return (L("Patch Compliance"), .patch) }
    if name.contains("update") { return (L("OS Updates"), .updates) }
    if name.contains("polic") || name.contains("scope") || name.contains("profile") {
        return (L("Policies & Profiles"), .policyProfile)
    }
    if name.contains("extension attribute") { return (L("Extension Attributes"), .extensionAttributes) }
    if name.contains("group") { return (L("Groups & Searches"), .groupInventory) }
    if name.contains("mdm command") { return (L("Devices"), .devices) }
    switch finding.category.lowercased() {
    case "security": return (L("Security Posture"), .securityPosture)
    case "contact gap": return (L("Devices"), .devices)
    case "compliance": return (L("Compliance Posture"), .compliancePosture)
    case "hygiene": return (L("Policies & Profiles"), .policyProfile)
    default: return nil
    }
}

private func toneColor(_ tone: Pill.Tone) -> Color { StatusMark.color(for: tone) }

/// A newest snapshot that is there and is not a list: said, so the screen is not "Never" or a
/// result that found nothing.
private struct UnreadSnapshotBanner: View {
    let text: String
    /// Said after `text`, for a second warning on screen at the same time.
    var also: String?

    var body: some View {
        InlineBanner(
            icon: "exclamationmark.triangle", tone: .warn,
            announcement: [text, also].compactMap { $0 }.joined(separator: " ")
        ) {
            Text(text)
                .font(.footnote)
                .foregroundStyle(Theme.Colors.fg2)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - Config Doctor row (EPIC #182)

/// One part of a Config Doctor row with its own Confirm. Monospaced and selectable, since it
/// carries a path a person has to read whole and may want to copy.
private struct DoctorItemView: View {
    let item: DoctorRowItem
    let onAction: (DoctorAction) -> Void
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(item.text)
                .font(.caption.monospaced())
                .foregroundStyle(Theme.Text.tertiary(contrast))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            if let action = item.action {
                Button("Confirm") { onAction(action) }
                    .controlSize(.small)
            }
        }
        .padding(.vertical, 4)
    }
}

private struct DoctorRowView: View {
    let row: DoctorRow
    let onAction: (DoctorAction) -> Void
    /// The account-name removal running now, shown on its row in place of the button.
    var reduce: ReportEngine.AccountNameReduceRun? = nil
    var onStop: () -> Void = {}
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Pill(text: Self.label(row.severity), tone: tone, icon: Self.icon(row.severity))
                .frame(width: Self.pillGutter, alignment: .leading)
            VStack(alignment: .leading, spacing: 3) {
                Text(row.title)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Theme.Colors.fg)
                if row.items.isEmpty {
                    Text(row.detail)
                        .font(.caption)
                        .foregroundStyle(Theme.Text.tertiary(contrast))
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    ForEach(row.items) { item in
                        DoctorItemView(item: item, onAction: onAction)
                    }
                }
                if let hint = row.hint {
                    Text(hint)
                        .font(.caption2)
                        .foregroundStyle(Theme.Colors.fgMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let action = row.action {
                    if case .reduceAccountNames(let profile) = action, let reduce,
                       reduce.profile == profile {
                        AccountNameReduceProgress(run: reduce, onStop: onStop)
                    } else {
                        Button(actionTitle(action)) { onAction(action) }
                            .accessibilityLabel(actionAccessibilityLabel(action))
                            .controlSize(.small)
                            .padding(.top, 2)
                            .disabled(reduce != nil)
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .accessibilityElement(children: hasButton ? .contain : .combine)
    }

    private func actionTitle(_ action: DoctorAction) -> String {
        switch action {
        case .confirmSharedConfig: row.items.isEmpty ? L("Confirm") : L("Confirm all")
        case .acknowledgeFirstSightReview(let entries):
            entries.count > 1 ? L("Confirm all") : L("Confirm")
        case .reduceAccountNames: L("Remove account names…")
        case .treatAsShared: L("Treat as shared…")
        case .moveHalfCopiedBackups: L("Move them to the merged folder…")
        case .stopTreatingAsShared: L("Stop treating as shared…")
        }
    }

    private func actionAccessibilityLabel(_ action: DoctorAction) -> String {
        switch action {
        case .acknowledgeFirstSightReview: L("Confirm first-sight values")
        default: actionTitle(action)
        }
    }

    private var hasButton: Bool {
        row.action != nil || row.items.contains { $0.action != nil }
    }

    /// Every row's pill sits in one gutter, as wide as its widest label and icon.
    static var pillGutter: CGFloat {
        let all: [DoctorSeverity] = [.pass, .suggest, .warn, .fail]
        return PageTableMetrics.pillColumn(
            all.map(label), floor: 86, glyph: true, icons: all.map(icon))
    }

    static func label(_ severity: DoctorSeverity) -> String {
        switch severity {
        case .pass: "OK"
        case .suggest: L("Suggest")
        case .warn: L("Warning")
        case .fail: L("Error")
        }
    }

    static func icon(_ severity: DoctorSeverity) -> String {
        switch severity {
        case .pass: "checkmark.circle.fill"
        case .suggest: "lightbulb.fill"
        case .warn: "exclamationmark.triangle.fill"
        case .fail: "xmark.octagon.fill"
        }
    }

    private var tone: Pill.Tone {
        switch row.severity {
        case .pass: .teal
        case .suggest: .gold
        case .warn: .warn
        case .fail: .danger
        }
    }
}

/// The account-name removal on its Doctor row while it runs: counts so far, and Stop. Polls the
/// run, which the pass updates off the main actor.
struct AccountNameReduceProgress: View {
    let run: ReportEngine.AccountNameReduceRun
    let onStop: () -> Void
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(Self.line(run.record, stopping: run.stopRequested))
                    .font(.caption)
                    .foregroundStyle(Theme.Text.tertiary(contrast))
                Button(L("Stop")) { onStop() }
                    .controlSize(.small)
                    .disabled(run.stopRequested)
            }
        }
        .padding(.top, 2)
    }

    nonisolated static func line(
        _ record: ReportEngine.AccountNameReduceRecord?, stopping: Bool
    ) -> String {
        if stopping { return L("Stopping after the current file…") }
        guard let record else { return L("Removing account names…") }
        return L("Removing account names: \(record.checked) checked, \(record.reduced) reduced")
    }
}

/// Asks before a workspace is treated as shared, or stops being. A sheet, since the text can be
/// taller than a small display and a system dialog does not scroll: the text scrolls and the
/// buttons stay below it.
struct SharedWorkspaceSheet: View {
    let title: String
    let message: String
    let confirmTitle: String
    /// A destructive confirm is drawn as one, and Return does not press it.
    var isDestructive = false
    let onConfirm: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var isAnswered = false
    @State private var position = ScrollPosition(edge: .top)
    @State private var scrolled = ScrollGeometry(
        contentOffset: .zero, contentSize: .zero, contentInsets: .init(), containerSize: .zero)
    @FocusState private var isTextFocused: Bool

    /// The offset with the end of the text in view; 0 when all of it fits.
    private var endOffset: CGFloat {
        max(0, scrolled.contentSize.height - scrolled.containerSize.height)
    }

    static func treating(
        _ shown: SharedConfigPin.TreatAsShared, onConfirm: @escaping () -> Void
    ) -> Self {
        Self(
            title: L("Treat this workspace as shared on this Mac?"),
            message: AuditView.treatAsSharedMessage(shown),
            confirmTitle: L("Treat as shared"), onConfirm: onConfirm)
    }

    static func stopping(
        _ plan: SharedConfigPin.StopTreatingAsShared, onConfirm: @escaping () -> Void
    ) -> Self {
        Self(
            title: L("Stop treating this workspace as shared on this Mac?"),
            message: AuditView.stopTreatingAsSharedMessage(plan),
            confirmTitle: L("Stop treating as shared"), isDestructive: true,
            onConfirm: onConfirm)
    }

    /// One entry per line of the message, so VoiceOver reads them one at a time rather than as
    /// one long text.
    nonisolated static func paragraphs(_ message: String) -> [String] {
        message.components(separatedBy: "\n\n")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title)
                .font(Theme.Fonts.serif(22, weight: .bold))
                .foregroundStyle(Theme.Colors.fg)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
                .padding(EdgeInsets(top: 24, leading: 24, bottom: 16, trailing: 24))
            Divider().background(Theme.Colors.hairlineStrong)
            scrollingText
            Divider().background(Theme.Colors.hairlineStrong)
            footer.padding(EdgeInsets(top: 12, leading: 24, bottom: 12, trailing: 24))
        }
        .frame(width: 560)
        // As tall as the text needs, up to a height that fits a 768 pt display.
        .frame(maxHeight: 440)
        .fixedSize(horizontal: false, vertical: true)
        .background(Theme.Colors.winBG)
        // With Keyboard navigation on, macOS 15 moves focus off the text as the sheet appears.
        .task {
            await Task.yield()
            isTextFocused = true
        }
    }

    private var scrollingText: some View {
        let paragraphs = Self.paragraphs(message)
        return ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(paragraphs.indices, id: \.self) { index in
                    Text(paragraphs[index])
                        .font(.callout)
                        .foregroundStyle(Theme.Colors.fg)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollIndicatorsFlash(onAppear: true)
        .scrollPosition($position)
        .onScrollGeometryChange(
            for: ScrollGeometry.self, of: { $0 }, action: { scrolled = $1 })
        // A scroll view takes no keys of its own, so the text could not be read without a pointer.
        .focusable()
        .focused($isTextFocused)
        .onAppear { isTextFocused = true }
        .onKeyPress(keys: [.downArrow, .upArrow, .pageDown, .pageUp, .home, .end, .space]) {
            scroll($0)
        }
    }

    private func scroll(_ press: KeyPress) -> KeyPress.Result {
        guard let target = Self.scrollTarget(
            press.key, shift: press.modifiers.contains(.shift), offset: scrolled.contentOffset.y,
            visible: scrolled.containerSize.height, end: endOffset)
        else { return .ignored }
        position.scrollTo(y: target)
        return .handled
    }

    /// Where a key scrolls the text to; nil leaves Space alone when all of the text is in view.
    nonisolated static func scrollTarget(
        _ key: KeyEquivalent, shift: Bool, offset: CGFloat, visible: CGFloat, end: CGFloat
    ) -> CGFloat? {
        if key == .space, end < 1 { return nil }
        let page = visible - 40
        let target: CGFloat = switch key {
        case .downArrow: offset + 40
        case .upArrow: offset - 40
        case .pageDown: offset + page
        case .pageUp: offset - page
        case .space: shift ? offset - page : offset + page
        case .home: 0
        default: end
        }
        return min(max(0, target), end)
    }

    private var footer: some View {
        HStack {
            // Scroll bars can stay hidden, so this says that text remains below.
            if scrolled.contentOffset.y < endOffset - 1 {
                Image(systemName: "chevron.down")
                    .foregroundStyle(Theme.Colors.fgMuted)
                    .accessibilityHidden(true)
            }
            Spacer()
            PNPButton(title: L("Cancel"), style: .ghost) {
                isAnswered = true
                dismiss()
            }
            .keyboardShortcut(.cancelAction)
            PNPButton(title: confirmTitle, style: isDestructive ? .danger : .gold) {
                guard !isAnswered else { return }
                isAnswered = true
                dismiss()
                onConfirm()
            }
            .keyboardShortcut(isDestructive ? nil : .defaultAction)
        }
    }
}

#if DEBUG
#Preview("Instance Health Audit") { sortedPagePreview(AuditView(), sorts: [:]) }

/// The integrity card, then the plain line, from made-up counts: nothing is read.
#Preview("Snapshot integrity, card and plain line") {
    VStack(alignment: .leading, spacing: 16) {
        AuditView.integrityCard(
            SnapshotManifest.WorkspaceVerificationSummary(corrupt: 1, omitted: 3, mismatch: 2),
            contrast: .standard)
        AuditView.integrityCard(
            SnapshotManifest.WorkspaceVerificationSummary(omitted: 3), contrast: .standard)
    }
    .fixedSize(horizontal: false, vertical: true)
    .padding(24)
    .frame(width: PageScaffold<EmptyView>.minSupportedWidth)
    .background(Theme.Colors.winBG)
    .preferredColorScheme(.dark)
}

/// Both tabs' header with a saved file that could not be read.
#Preview("Header, last run not read") {
    VStack(spacing: 24) {
        ForEach(0..<2, id: \.self) { tab in
            PageHeader(
                kicker: L("Health & Hygiene"),
                title: tab == 0 ? L("Instance Health Audit") : L("Computer Group Hygiene"),
                wrapsTrailing: true
            ) {
                AuditView.runLine(
                    tab: tab, loading: false, audit: nil, auditNotRead: true,
                    hygiene: nil, hygieneNotRead: true)
            }
        }
    }
    .padding(24)
    .frame(width: PageScaffold<EmptyView>.minSupportedWidth)
    .background(Theme.Colors.winBG)
    .preferredColorScheme(.dark)
}

#Preview("Group hygiene") { sortedPagePreview(AuditView(selectedTab: 1), sorts: [:]) }

/// A narrow column sorted descending, to check its header keeps its title beside the chevron.
#Preview("Group hygiene, sorted by Members") {
    sortedAuditPreview(key: "tableSort.audit.hygiene", stored: "members:desc", tab: 1)
}

#Preview("Findings, sorted by Affected") {
    sortedAuditPreview(key: "tableSort.audit.findings", stored: "affected:desc", tab: 0)
}

/// The two text columns whose headers a sort arrow sits beside at the narrowest window.
#Preview("Findings, sorted by Severity") {
    sortedAuditPreview(key: "tableSort.audit.findings", stored: "severity:asc", tab: 0)
}

#Preview("Findings, sorted by Category") {
    sortedAuditPreview(key: "tableSort.audit.findings", stored: "category:asc", tab: 0)
}

/// The Audit page opened on a stored sort.
@MainActor private func sortedAuditPreview(key: String, stored: String, tab: Int) -> some View {
    sortedPagePreview(AuditView(selectedTab: tab), sorts: [key: stored])
}

#Preview("Config Doctor, source not permitted") {
    let bare = FailureCause(kind: .missingPermission, names: [], hint: nil, exitCode: 5)
    let rows = ConfigDoctorService.serverHealthRows(
        refused: [ReportEngine.restrictedSoftwareKind: bare],
        catalogPrivileges: CommandCatalog.supplementalNames(forKind:))
    return Card(padding: 0) {
        VStack(spacing: 0) {
            ForEach(rows, id: \.id) { DoctorRowView(row: $0, onAction: { _ in }) }
        }
    }
    .padding(.horizontal, Theme.Metrics.pagePadH)
    .frame(width: PageScaffold<EmptyView>.minSupportedWidth)
    .padding(.vertical)
    .background(Theme.Colors.winBG)
    .preferredColorScheme(.dark)
}

/// The row as `ConfigDoctorService` builds it, with its own title and hint.
private func firstSightPreviewRow(_ entries: [(SharedConfigPin.ReviewEntry, String)]) -> DoctorRow {
    let items = entries.map {
        DoctorRowItem(id: $0.0.key.rawValue, text: $0.0.key.rawValue
            + "\n  in use: \($0.0.current)" + $0.1)
    }
    return DoctorRow(
        id: "shared_config.first_sight_review", severity: .suggest,
        title: ConfigDoctorService.firstSightReviewTitle,
        detail: items.map(\.text).joined(separator: "\n\n"),
        hint: ConfigDoctorService.firstSightReviewHint,
        action: .acknowledgeFirstSightReview(
            entries.filter { $0.1.isEmpty }.map(\.0)),
        items: items)
}

#Preview("Config Doctor, first-sight review") {
    let url = SharedConfigPin.ReviewEntry(
        key: .notifyURL, current: "\"hooks.example.com (a1b2c3d4)\"", currentToken: "a1b2c3d4")
    let detail = SharedConfigPin.ReviewEntry(
        key: .notifyDetail, current: "\"full\"", currentToken: "full")
    let logo = SharedConfigPin.ReviewEntry(
        key: .brandingLogoPath, current: "\"branding/team-logo.png\"",
        currentToken: "branding/team-logo.png")
    return Card(padding: 0) {
        DoctorRowView(
            row: firstSightPreviewRow([(url, ""), (detail, ""), (logo, "")]), onAction: { _ in })
    }
    .padding(.horizontal, Theme.Metrics.pagePadH)
    .frame(width: PageScaffold<EmptyView>.minSupportedWidth)
    .padding(.vertical)
    .background(Theme.Colors.winBG)
    .preferredColorScheme(.dark)
}

#Preview("Config Doctor, first-sight review, one value to retype") {
    let url = SharedConfigPin.ReviewEntry(
        key: .notifyURL, current: "\"hooks.example.com (a1b2c3d4)\"", currentToken: "a1b2c3d4")
    let logo = SharedConfigPin.ReviewEntry(
        key: .brandingLogoPath,
        current: "\"branding/a-folder-with-a-long-name/team-logo\u{200B}.png\"",
        currentToken: "long")
    let note = "\n  has hidden characters; retype it in the app to confirm it"
    return Card(padding: 0) {
        DoctorRowView(
            row: firstSightPreviewRow([(url, ""), (logo, note)]), onAction: { _ in })
    }
    .padding(.horizontal, Theme.Metrics.pagePadH)
    .frame(width: PageScaffold<EmptyView>.minSupportedWidth)
    .padding(.vertical)
    .background(Theme.Colors.winBG)
    .preferredColorScheme(.dark)
}

#Preview("Config Doctor, treat this workspace as shared") {
    let logo = SharedConfigPin.Drift(
        key: .brandingLogoPath, pinned: "", current: "/Library/Branding/logo.png",
        pinnedIsNote: true)
    let url = SharedConfigPin.ReviewEntry(
        key: .notifyURL, current: "hooks.example.com (a1b2c3d4)", currentToken: "a1b2c3d4")
    let shown = SharedConfigPin.TreatAsShared(held: [logo], review: [url])
    let workspace = URL(fileURLWithPath: "/workspace")
    return Card(padding: 0) {
        DoctorRowView(
            row: ConfigDoctorService.treatAsSharedRow(
                shown, profile: "team-reports", workspace: workspace),
            onAction: { _ in })
    }
    .padding(.horizontal, Theme.Metrics.pagePadH)
    .frame(width: PageScaffold<EmptyView>.minSupportedWidth)
    .padding(.vertical)
    .background(Theme.Colors.winBG)
    .preferredColorScheme(.dark)
}

#Preview("Config Doctor, treat as shared, nothing held, and the pinned-here row") {
    let workspace = URL(fileURLWithPath: "/workspace")
    let shown = SharedConfigPin.TreatAsShared(held: [], review: [])
    let logo = SharedConfigPin.Drift(
        key: .brandingLogoPath, pinned: "", current: "/Library/Branding/logo.png",
        pinnedIsNote: true)
    return Card(padding: 0) {
        VStack(alignment: .leading, spacing: 0) {
            DoctorRowView(
                row: ConfigDoctorService.treatAsSharedRow(
                    shown, profile: "team-reports", workspace: workspace),
                onAction: { _ in })
            DoctorRowView(
                row: ConfigDoctorService.pinnedHereRow(
                    profile: "team-reports",
                    release: SharedConfigPin.StopTreatingAsShared(
                        released: [logo],
                        pin: SharedConfigPin.current(fromYAML: "", profile: nil)!),
                    workspace: workspace),
                onAction: { _ in })
        }
    }
    .padding(.horizontal, Theme.Metrics.pagePadH)
    .frame(width: PageScaffold<EmptyView>.minSupportedWidth)
    .padding(.vertical)
    .background(Theme.Colors.winBG)
    .preferredColorScheme(.dark)
}

#Preview("Treat as shared sheet, longest text") {
    let keys = SharedConfigPin.Key.allCases
    let shown = SharedConfigPin.TreatAsShared(
        held: keys.dropLast(3).map {
            SharedConfigPin.Drift(key: $0, pinned: "", current: "x")
        },
        review: keys.suffix(3).map {
            SharedConfigPin.ReviewEntry(key: $0, current: "x", currentToken: "x")
        })
    return SharedWorkspaceSheet.treating(shown, onConfirm: {})
        .preferredColorScheme(.dark)
}

#Preview("Treat as shared sheet, shortest text") {
    let shown = SharedConfigPin.TreatAsShared(held: [], review: [])
    return SharedWorkspaceSheet.treating(shown, onConfirm: {})
        .preferredColorScheme(.dark)
}

#Preview("Stop treating as shared sheet, longest text") {
    let released = SharedConfigPin.Key.allCases.map {
        SharedConfigPin.Drift(key: $0, pinned: "", current: "x")
    }
    if let pin = SharedConfigPin.current(fromYAML: "", profile: nil) {
        SharedWorkspaceSheet.stopping(.init(released: released, pin: pin), onConfirm: {})
            .preferredColorScheme(.dark)
    }
}

#Preview("Stop treating as shared sheet, ordinary text") {
    if let pin = SharedConfigPin.current(fromYAML: "", profile: nil) {
        SharedWorkspaceSheet.stopping(.init(released: [], pin: pin), onConfirm: {})
            .preferredColorScheme(.dark)
    }
}

#Preview("Config Doctor, treat as shared, German text") {
    let row = DoctorRow(
        id: "shared_config.treat_as_shared", severity: .pass,
        title: "Optional: Diesen Arbeitsbereich auf diesem Mac als geteilt behandeln",
        detail: "Die App erkennt diesen Ordner nicht als geteilt, daher gilt eine Änderung an "
            + "config.yaml durch jemand anderen ab dem nächsten Lauf. Wenn andere Personen auf "
            + "eine Weise darauf schreiben, die die App nicht erkennen kann (Dateifreigabe von "
            + "diesem Mac, ein Synchronisierungswerkzeug ohne Markierung), behandeln Sie ihn als "
            + "geteilt: Dieser Mac behält dann eine eigene Kopie der wichtigen Werte und bittet "
            + "Sie, eine Änderung zu bestätigen, bevor sie verwendet wird.\n\n"
            + "Zurückgehalten, bis Sie bestätigen:\n\nbranding.logo_path\n"
            + "  in config.yaml: \"/Library/Branding/logo.png\"\n"
            + "  Ziel:    /Library/Branding/logo.png (außerhalb dieses Arbeitsbereichs)",
        hint: "Die Fixierung bleibt auf diesem Mac bestehen, bis Sie die Behandlung als geteilt "
            + "beenden. Ein geänderter Wert wartet auf Ihre Bestätigung.",
        action: .treatAsShared(
            profile: "team-reports", SharedConfigPin.TreatAsShared(held: [], review: [])))
    return Card(padding: 0) { DoctorRowView(row: row, onAction: { _ in }) }
        .padding(.horizontal, Theme.Metrics.pagePadH)
        .frame(width: PageScaffold<EmptyView>.minSupportedWidth)
        .padding(.vertical)
        .background(Theme.Colors.winBG)
        .preferredColorScheme(.dark)
}

/// The row `ConfigDoctorService.run` builds for a config.yaml that does not read: the reason in
/// the detail, the repair as the hint, no button.
private func unreadableConfigPreviewRow(_ error: ConfigLoader.LoadError) -> DoctorRow {
    let text = ConfigDoctorService.parseText(for: error)
    return ConfigDoctorService.parseRow(detail: text.detail, hint: text.hint)
}

#Preview("Config Doctor, config.yaml is a link, and missing") {
    let url = URL(fileURLWithPath: "/workspace/config.yaml")
    return Card(padding: 0) {
        VStack(spacing: 0) {
            DoctorRowView(
                row: unreadableConfigPreviewRow(.linked(url, hard: false)), onAction: { _ in })
            DoctorRowView(
                row: unreadableConfigPreviewRow(.fileNotFound(url)), onAction: { _ in })
        }
    }
    .padding(.horizontal, Theme.Metrics.pagePadH)
    .frame(width: PageScaffold<EmptyView>.minSupportedWidth)
    .padding(.vertical)
    .background(Theme.Colors.winBG)
    .preferredColorScheme(.dark)
}

/// The longest of the reasons, and the German text of the same row for its length (a preview
/// shows English).
#Preview("Config Doctor, config.yaml not UTF-8 or not allowed, with German text") {
    let url = URL(fileURLWithPath: "/workspace/config.yaml")
    let german = DoctorRow(
        id: "config.parse", severity: .fail, title: "Config konnte nicht gelesen werden",
        detail: "config.yaml ist kein UTF-8-Text, oder dieser Mac durfte sie nicht lesen; "
            + "deshalb wurde sie nicht gelesen.",
        hint: "Stellen Sie eine Kopie der Datei wieder her, oder verwenden Sie in Konfiguration "
            + "„Standardkonfiguration wiederherstellen…“.")
    return Card(padding: 0) {
        VStack(spacing: 0) {
            DoctorRowView(
                row: unreadableConfigPreviewRow(.encodingError(url)), onAction: { _ in })
            DoctorRowView(row: german, onAction: { _ in })
        }
    }
    .padding(.horizontal, Theme.Metrics.pagePadH)
    .frame(width: PageScaffold<EmptyView>.minSupportedWidth)
    .padding(.vertical)
    .background(Theme.Colors.winBG)
    .preferredColorScheme(.dark)
}

/// The three ways the row reads, and the German text of the longest for its length (a preview
/// shows English). No row has a button: the fix is a restart or Login Items.
#Preview("Config Doctor, scheduled runs not starting, with German text") {
    let german = DoctorRow(
        id: ConfigDoctorService.backgroundItemFindingID, severity: .warn,
        title: "Hintergrundobjekt",
        detail: "Geplante Läufe starten nicht, und \(ProductName.display) darf nicht im "
            + "Hintergrund laufen.",
        hint: "Aktivieren Sie die App unter Anmeldeobjekte › Im Hintergrund erlauben "
            + "(dort steht sie möglicherweise als \(ProductName.listedName)).")
    let verdicts: [TickerWakeCheck.Verdict] = [.silent, .notAllowed, .unreadable]
    let rows = verdicts.flatMap(ConfigDoctorService.backgroundItemRows) + [german]
    return Card(padding: 0) {
        VStack(spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.offset) {
                DoctorRowView(row: $0.element, onAction: { _ in })
            }
        }
    }
    .padding(.horizontal, Theme.Metrics.pagePadH)
    .frame(width: PageScaffold<EmptyView>.minSupportedWidth)
    .padding(.vertical)
    .background(Theme.Colors.winBG)
    .preferredColorScheme(.dark)
}

private func halfCopyPreviewFolders(_ count: Int) -> HalfCopiedBackups.Found {
    HalfCopiedBackups.Found(folders: (1...count).map { index in
        HalfCopiedBackups.Folder(
            name: ".scheduled-\(index).tmp-\(String(format: "%08X", index))-4C2A-9E1B-5D3F7A60B1C2",
            bytes: Int64(index) * 412_000_000, changed: Date(timeIntervalSince1970: 1_766_000_000))
    })
}

#Preview("Config Doctor, half-copied backups, three folders and many") {
    Card(padding: 0) {
        VStack(alignment: .leading, spacing: 0) {
            DoctorRowView(
                row: ConfigDoctorService.halfCopiedBackupRow(
                    halfCopyPreviewFolders(3), profile: "team-reports"),
                onAction: { _ in })
            DoctorRowView(
                row: ConfigDoctorService.halfCopiedBackupRow(
                    halfCopyPreviewFolders(15), profile: "team-reports"),
                onAction: { _ in })
        }
    }
    .padding(.horizontal, Theme.Metrics.pagePadH)
    .frame(width: PageScaffold<EmptyView>.minSupportedWidth)
    .padding(.vertical)
    .background(Theme.Colors.winBG)
    .preferredColorScheme(.dark)
}

#Preview("Newest audit and group analysis not read") {
    VStack(alignment: .leading, spacing: 16) {
        UnreadSnapshotBanner(text: L("The latest audit snapshot could not be read, so its findings are not listed. Run an audit to replace it."))
        UnreadSnapshotBanner(text: L("The latest group analysis could not be read, so its result is not listed. Run Analyze Groups to replace it."))
    }
    .padding(.horizontal, Theme.Metrics.pagePadH)
    .frame(width: PageScaffold<EmptyView>.minSupportedWidth)
    .padding(.vertical)
    .background(Theme.Colors.winBG)
    .preferredColorScheme(.dark)
}

#Preview("Config Doctor, half-copied backups, the confirmation's text and a partial result") {
    let result = HalfCopiedBackups.Moved(
        moved: [".scheduled-1.tmp-0"], stayed: [.init(name: ".scheduled-2.tmp-1",
                                                      reason: L("permission was denied"))],
        destination: URL(
            fileURLWithPath: "/workspaces/_merged/team-reports-half-copies-20261221-120000"))
    return VStack(alignment: .leading, spacing: 16) {
        Text(AuditView.halfCopyTitle(halfCopyPreviewFolders(3))).font(.headline)
        Text(AuditView.halfCopyMessage)
        Text(AuditView.halfCopyToast(result, of: 2).message)
            .foregroundStyle(Theme.Colors.fgMuted)
    }
    .font(.callout)
    .padding(20)
    .frame(width: 480, alignment: .leading)
    .background(Theme.Colors.winBG)
    .preferredColorScheme(.dark)
}

#Preview("Account-name removal running") {
    AccountNameReduceProgress(
        run: ReportEngine.AccountNameReduceRun(profile: "Example"), onStop: {})
        .padding()
        .frame(width: PageScaffold<EmptyView>.minSupportedWidth)
        .preferredColorScheme(.dark)
}

/// Demo rows of one state, as Config Doctor lists them.
@MainActor private func accountNameRowsPreview(
    _ pass: ConfigDoctorService.AccountNamePass, shared: Bool = false
) -> some View {
    let rows = ConfigDoctorService.accountNameRows(
        profile: "Example", configured: false, effective: false, pass: pass,
        onSharedStorage: { shared })
    return VStack(alignment: .leading, spacing: 0) {
        ForEach(rows) { DoctorRowView(row: $0, onAction: { _ in }) }
    }
    .frame(width: PageScaffold<EmptyView>.minSupportedWidth)
    .background(Theme.Colors.winBG)
    .preferredColorScheme(.dark)
}

@MainActor private func previewPass(
    waits: [SavedCopyFolders.Wait] = [], kept: [SavedCopyFolders.Kept?] = [],
    finished: Bool = false, newFolder: Bool = false, keeps: Bool = false,
    heldBy: ReportEngine.AccountNameReduceVeto? = nil
) -> ConfigDoctorService.AccountNamePass {
    var record = ReportEngine.AccountNameReduceRecord(startedAt: Date(timeIntervalSince1970: 0))
    record.complete = finished && waits.isEmpty
    record.completedAt = record.startedAt
    record.waiting = waits.count
    var pass = ConfigDoctorService.AccountNamePass(
        setting: keeps ? .keep : .absent, record: finished ? record : nil, gateLocal: true)
    pass.newFolder = newFolder
    pass.heldBy = heldBy
    pass.merged.waits = waits
    pass.merged.ready = kept.enumerated().map {
        .init(name: "Example-Platform-\($0.offset)", kept: $0.element)
    }
    return pass
}

#Preview("Doctor rows, a merge to finish") {
    VStack(spacing: 12) {
        accountNameRowsPreview(previewPass(
            waits: [.merge(workspace: "Example", beganHere: true)], finished: true))
        accountNameRowsPreview(previewPass(
            waits: [.merge(workspace: "Example", beganHere: false)]), shared: true)
        accountNameRowsPreview(previewPass(
            waits: [.record(workspace: "Example")], finished: true))
    }
}

#Preview("Doctor rows, another Mac or a folder") {
    VStack(spacing: 12) {
        accountNameRowsPreview(previewPass(waits: [.peer(host: "Example Mac")], finished: true))
        accountNameRowsPreview(previewPass(
            waits: [.folder("_merged", isLink: true)], finished: true))
        accountNameRowsPreview(previewPass(
            waits: [.folder("Example-Platform-20260101-120000", isLink: false)], finished: true))
    }
}

#Preview("Doctor rows, new and kept merged folders") {
    VStack(spacing: 12) {
        accountNameRowsPreview(previewPass(finished: true, newFolder: true), shared: true)
        accountNameRowsPreview(previewPass(
            kept: [.setting, .setting, .unknown, .workspace], finished: true))
        accountNameRowsPreview(previewPass(kept: [.workspace, .workspace], finished: true))
        accountNameRowsPreview(previewPass(kept: [nil, nil], keeps: true), shared: true)
    }
}

#Preview("Doctor rows, held back by another workspace") {
    let whys: [ReportEngine.AccountNameReduceVeto.Why] = [
        .keeps, .notBoolean, .unreadable, .noDataFolder, .mistypedArchive, .rootUnlistable
    ]
    VStack(spacing: 12) {
        ForEach(whys.indices, id: \.self) { index in
            accountNameRowsPreview(previewPass(
                heldBy: .init(workspace: "Example", why: whys[index])))
        }
    }
}

#Preview("Doctor rows, Lost Mode not yet checked") {
    VStack(spacing: 0) {
        ForEach(ConfigDoctorService.lostModeUncheckedRows(cloud: 120, other: 345)) {
            DoctorRowView(row: $0, onAction: { _ in })
        }
    }
    .frame(width: PageScaffold<EmptyView>.minSupportedWidth)
    .background(Theme.Colors.winBG)
    .preferredColorScheme(.dark)
}
#endif
