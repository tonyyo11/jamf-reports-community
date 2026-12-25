import SwiftUI
import AppKit

struct ReportsView: View {
    @Environment(WorkspaceStore.self) private var workspace
    @State private var bridge = CLIBridge()
    @State private var filter: String

    /// `filter` is the type tab it opens on; a preview passes another.
    init(filter: String = "All") { _filter = State(initialValue: filter) }
    @State private var selectedReports = Set<Report.ID>()
    @State private var reports: [Report] = []
    /// The table's sort, kept per Mac as `<column>:asc|desc` (`TableSort`); "" is its default.
    @AppStorage("tableSort.reports") private var sortRaw = ""
    /// The list sorted off the main actor: it holds every report, archived ones too.
    @State private var sortedReports = SortedRows<Report>()
    /// Bumped to re-read the library after a run wrote a file.
    @State private var reloads = 0
    /// Each listed report's file, read with the list so Open, Reveal and Quick Look never list.
    @State private var reportURLs: [String: URL] = [:]
    /// The `dataSource` the lists were read for; another source's reports are never shown.
    @State private var loadedSource: String?
    /// Where `output.output_dir` sends reports; nil until the first `reload`.
    @State private var reportsFolder: URL?
    @State private var reportStats = ReportLibrary.Stats(count: 0, totalBytes: 0, archivedCount: 0)
    @State private var snapshotFamilies: [SnapshotFamily] = []
    @State private var showGenerate = false
    /// Read before the Generate sheet opens; see `presentGenerate`.
    @State private var generateFreshness: SnapshotFreshness.Decision?
    /// Read with it: whether the workbook holds only the Protect tabs.
    @State private var generateProtectOnly = false
    @State private var isGeneratingPDF = false
    @State private var isExportingCSV = false
    /// A failed PDF or CSV export, shown while the workspace it was made for is live.
    @State private var reportError: ProfileSaveNote?
    @State private var searchText = ""
    @FocusState private var isSearchFocused: Bool
    @State private var profileFilter: Set<String> = []
    @State private var availableProfiles: [String] = []
    @State private var showPeriodReport = false
    @State private var showQuickLook = false
    @State private var quickLookURL: URL? = nil

    private var reportsDirectory: URL {
        reportsFolder ?? (ProfileService.workspaceURL(for: workspace.profile)
            ?? WorkspaceRootStore.defaultRoot)
            .appendingPathComponent(WorkspacePaths.generatedReportsDirName, isDirectory: true)
    }

    /// The header's folder. Demo mode names the demo workspace, not this Mac's
    /// configured root, which may be a synced team folder.
    private var reportsFolderDisplayPath: String {
        workspace.demoMode
            ? DemoData.workspaceDisplayPath(
                profile: DemoData.org.profile,
                subpath: WorkspacePaths.generatedReportsDirName) + "/"
            : WorkspaceRootStore.displayPath(of: reportsDirectory, profile: workspace.profile) + "/"
    }

    private func revealReportsFolder() {
        // Demo reports are not on disk; the demo profile's folder could be real.
        guard !workspace.demoMode else { return }
        SystemActions.openFolder(reportsDirectory, profile: workspace.profile)
    }

    private var filteredReports: [Report] {
        let typeFiltered: [Report]
        if filter == "All" {
            typeFiltered = reports
        } else {
            typeFiltered = reports.filter { $0.name.lowercased().hasSuffix(".\(filter.lowercased())") }
        }

        return Self.filteredReports(
            reports: typeFiltered,
            searchText: searchText,
            profileFilter: profileFilter
        )
    }

    private var sort: Binding<[TableSort<Report>]> {
        TableSort.binding(raw: $sortRaw, default: Self.defaultSort, columns: Self.sortColumns)
    }

    private var sortStored: String { sort.wrappedValue.first?.stored ?? "" }

    /// What the sorted rows were, or are to be, built from: either changing re-sorts.
    private struct SortInput: Equatable {
        let rows: [Report]
        let stored: String
    }

    private func resort(_ input: SortInput) async {
        guard let built = await SortedRows.built(
            source: input.rows, by: sort.wrappedValue.first, value: Self.sortValue)
        else { return }
        sortedReports = built
    }

    /// The first click sorts in `order`: a size or a date opens largest and newest first.
    private func token(_ column: Column, order: SortOrder = .forward) -> TableSort<Report> {
        TableSort(column: column.rawValue, order: order)
    }

    private var snapshotCount: Int {
        snapshotFamilies.reduce(0) { $0 + $1.snapshotCount }
    }

    /// Pure filter function for testing. Search matches report name and source
    /// (ignoring case and accents, in the language's rules). A report belongs to the profile its filename names, compared
    /// exactly, so `acme` never takes in `acme-dev` reports sharing a folder with it;
    /// an empty `profileFilter` shows every report.
    /// "3 of 23 reports" while a search or filter hides some, as the Devices header does.
    nonisolated static func countTitle(shown: Int, total: Int) -> String {
        if shown < total {
            return total == 1 ? L("\(shown) of 1 report") : L("\(shown) of \(total) reports")
        }
        return total == 1 ? L("1 report") : L("\(total) reports")
    }

    static func filteredReports(
        reports: [Report],
        searchText: String,
        profileFilter: Set<String>
    ) -> [Report] {
        let trimmedSearch = searchText.trimmingCharacters(in: .whitespacesAndNewlines)

        return reports.filter { report in
            // Search filter: match name or source, ignoring case and accents
            let searchMatch: Bool
            if trimmedSearch.isEmpty {
                searchMatch = true
            } else {
                searchMatch = "\(report.name) \(report.source)".localizedStandardContains(trimmedSearch)
            }

            let profileMatch = profileFilter.isEmpty
                || profile(fromReportFilename: report.name).map(profileFilter.contains) == true

            return searchMatch && profileMatch
        }
    }

    /// Filename's and Type's ideals: what Sheets and Devices leave of the page's table width,
    /// so both stay in view at scroll position zero on a 640 pt page (a translated header
    /// widens them). Filename, whose middle gives way by design, gives up width first, down to
    /// `filenameFloor`, then Type, down to 110.
    nonisolated static func leadWidths(
        sheets: CGFloat, devices: CGFloat
    ) -> (filename: CGFloat, type: CGFloat) {
        let left = PageTableMetrics.pageTableWidth
            - PageTableMetrics.columnsWidth([0, 0, sheets, devices])
        let type = min(180, max(110, left - filenameFloor))
        return (min(240, max(filenameFloor, left - type)), type)
    }

    /// The Sheets and Devices columns: 44 and 52 pt, or their title in bold with the sort chevron.
    nonisolated static func sheetsFit(title: String) -> (min: CGFloat, ideal: CGFloat, max: CGFloat?) {
        PageTableMetrics.headerFit(title, min: 44, ideal: 44, max: 72, sortable: true)
    }

    nonisolated static func devicesFit(title: String) -> (min: CGFloat, ideal: CGFloat, max: CGFloat?) {
        PageTableMetrics.headerFit(title, min: 52, ideal: 52, max: 84, sortable: true)
    }

    /// At 220 English Type was 169 pt and cut "Workbook · Mobile Inventory (iPad)" (170 pt in
    /// footnote); Type keeps 174 at 178, with the Sheets and Devices headers each holding their
    /// bold title and the sort chevron. The filename's middle gives way by design.
    nonisolated static let filenameFloor: CGFloat = 178

    /// The profile menu's label: "All Profiles", the one chosen, or how many.
    static func profileFilterLabel(_ selection: Set<String>) -> String {
        switch selection.count {
        case 0: return L("All Profiles")
        case 1: return selection.first ?? L("All Profiles")
        default: return L("\(selection.count) profiles")
        }
    }

    var body: some View {
        // Filtering reads every report's name, so a pass does it once.
        let filtered = filteredReports
        PageScaffold(spacing: 16) {
            header(shown: filtered.count)
            Card(padding: 0) {
                if isLoading {
                    ScreenLoadingCard(what: L("reports"))
                } else if reports.isEmpty {
                    emptyState
                } else if filtered.isEmpty {
                    noFilterMatches
                } else {
                    // A translated header keeps its width ("Tabellenblätter", "Appareils"), with
                    // room for the sort chevron beside it.
                    let sheets = Self.sheetsFit(title: L("Sheets"))
                    let devices = Self.devicesFit(title: L("Devices"))
                    let size = PageTableMetrics.headerFit(
                        L("Size"), min: 56, ideal: 56, max: 90, sortable: true)
                    let generated = PageTableMetrics.headerFit(
                        L("Generated"), min: FileDisplay.shortDateColumnWidth,
                        ideal: FileDisplay.shortDateColumnWidth, max: 170, sortable: true)
                    let lead = Self.leadWidths(sheets: sheets.ideal, devices: devices.ideal)
                    Table(
                        sortedReports.shown(for: filtered, sort: sortStored),
                        selection: $selectedReports, sortOrder: sort
                    ) {
                        TableColumn("Filename", sortUsing: token(.filename)) { r in
                            HStack(spacing: 8) {
                                Image(systemName: icon(for: r.name))
                                    .foregroundStyle(Theme.Colors.gold)
                                    .font(.system(size: 11))
                                    .accessibilityHidden(true)
                                // The date ends the name, so the middle is what gives way.
                                Mono(text: r.name, color: Theme.Colors.fg)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                    .tableCellText(r.name)
                            }
                            .accessibilityLabel(r.accessibilityLabel)
                        }
                        .width(min: Self.filenameFloor, ideal: lead.filename)
                        TableColumn("Type", sortUsing: token(.type)) { r in
                            Text(r.source).font(.footnote).lineLimit(1).tableCellText(r.source)
                        }
                        // "HTML report - Managed Report" was cut at 110 pt.
                        .width(min: 110, ideal: lead.type)
                        TableColumn("Sheets", sortUsing: token(.sheets, order: .reverse)) { r in
                            Mono(text: r.sheetsLabel).spokenDash(r.sheetsLabel)
                        }
                            .width(min: sheets.min, ideal: sheets.ideal, max: sheets.max)
                        TableColumn("Devices", sortUsing: token(.devices, order: .reverse)) { r in
                            let devices = r.devices.map { "\($0)" } ?? "—"
                            Mono(text: devices).spokenDash(devices)
                        }
                            .width(min: devices.min, ideal: devices.ideal, max: devices.max)
                        TableColumn("Generated", sortUsing: token(.generated, order: .reverse)) { r in
                            Mono(text: r.date).tableCellText(r.date)
                        }
                            .width(min: generated.min, ideal: generated.ideal, max: generated.max)
                        TableColumn("Size", sortUsing: token(.size, order: .reverse)) { r in
                            Mono(text: r.size).spokenDash(r.size)
                        }
                            .width(min: size.min, ideal: size.ideal, max: size.max)
                    }
                    .pageTableHeight(
                        rows: filtered.count, rowHeight: PageTableMetrics.reportRowHeight,
                        columns: [lead.filename, lead.type, sheets.ideal, devices.ideal,
                                  generated.ideal, size.ideal])
                    .scrollContentBackground(.hidden)
                    // Double-click or Return opens a report, as Open does.
                    .contextMenu(forSelectionType: Report.ID.self, menu: { selection in
                        if workspace.demoMode {
                            // Demo reports are not on disk, and looking one up
                            // by name would search a real workspace's folder.
                            Button("Reveal in Finder") {}.disabled(true)
                            Button("Open") {}.disabled(true)
                        } else if let reportID = selection.first,
                           let url = reportURLs[reportID] {
                            Button("Reveal in Finder") {
                                SystemActions.reveal(url, profile: workspace.profile)
                            }
                            Button("Open") {
                                SystemActions.open(url, profile: workspace.profile)
                            }
                            Button("Copy path") {
                                SystemActions.copyToClipboard(url.path)
                            }
                        }
                    }, primaryAction: { selection in
                        guard !workspace.demoMode, let reportID = selection.first,
                              let url = reportURLs[reportID] else { return }
                        SystemActions.open(url, profile: workspace.profile)
                    })
                }
            }
            summary
        }
        .task(id: SortInput(rows: filtered, stored: sortStored)) {
            await resort(SortInput(rows: filtered, stored: sortStored))
        }
        .searchable(text: $searchText, placement: .toolbar, prompt: "Search reports...")
        .searchFocused($isSearchFocused)
        .onReceive(NotificationCenter.default.publisher(for: .focusSearch)) { _ in isSearchFocused = true }
        .sheet(isPresented: $showPeriodReport) {
            PeriodReportSheet()
        }
        .sheet(isPresented: $showGenerate) {
            GenerateSheet(
                profile: workspace.profile, bridge: bridge, freshness: generateFreshness,
                schoolWorkspace: workspace.isSchoolWorkspace,
                noJamfPro: !workspace.environmentProducts.has(.jamfPro),
                protectOnlyWorkbook: generateProtectOnly,
                onGenerated: { reloads += 1 })
        }
        .sheet(isPresented: $showQuickLook) {
            NavigationStack {
                if let url = quickLookURL {
                    QuickLookPreview(url: url, profile: workspace.profile)
                        .navigationTitle("Preview")
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("Close") { showQuickLook = false }
                            }
                        }
                } else {
                    Text("Preview not available")
                        .foregroundStyle(.secondary)
                        .navigationTitle("Preview")
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("Close") { showQuickLook = false }
                            }
                        }
                }
            }
        }
        .onKeyPress(.space) {
            handleSpaceKeyPress()
            return .handled
        }
        .task(id: "\(workspace.demoMode)|\(workspace.profile)|\(reloads)") { await reload() }
    }

    private func header(shown: Int) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            PageHeader(
                kicker: L("Generated Reports"),
                breadcrumbs: [Breadcrumb(label: L("Overview"), action: { navigateToOverview() })],
                title: isLoading ? L("Reports")
                    : Self.countTitle(shown: shown, total: reports.count),
                // Until the read lands the folder is unknown: output_dir may move it.
                subtitle: isLoading ? L("Loading…") : reportsFolderDisplayPath,
                wrapsTrailing: true
            ) {
                WrappingRow {
                    PNPButton(title: L("Reveal in Finder"), icon: "folder") {
                        revealReportsFolder()
                    }
                    .disabled(workspace.demoMode || isLoading)
                    .help(workspace.demoMode
                          ? L("Demo reports are not on disk. Revealing their folder needs a live profile.")
                          : L("Open the Generated Reports folder in Finder"))
                    PNPButton(
                        title: L("Period report"),
                        icon: "calendar.badge.clock",
                        style: .neutral
                    ) {
                        // The sheet reads the workspace's summaries.
                        guard !workspace.demoMode else { return }
                        showPeriodReport = true
                    }
                    .disabled(workspace.demoMode)
                    .help(
                        workspace.demoMode
                        ? DemoData.liveOnlyHelp
                        : L("Fleet numbers for a period, with start, end and change")
                    )
                    PNPButton(
                        title: L("Generate\u{2026}"),
                        icon: "doc.badge.plus",
                        style: .gold
                    ) {
                        // The sheet runs jamf-cli against the selected profile.
                        guard !workspace.demoMode else { return }
                        Task { await presentGenerate() }
                    }
                    .disabled(workspace.demoMode || isGeneratingPDF || isExportingCSV)
                    .help(
                        workspace.demoMode
                        ? DemoData.liveOnlyHelp
                        : L("Choose a template or sheets and the formats, then generate")
                    )
                    // Both render Jamf Pro data; a Jamf School workspace has a workbook only.
                    if workspace.environmentProducts.has(.jamfPro) {
                        PNPButton(
                            title: isGeneratingPDF ? L("Generating...") : L("Export PDF"),
                            icon: "doc.richtext",
                            style: .neutral
                        ) {
                            generatePDFReport()
                        }
                        .disabled(workspace.demoMode || isLoading || isGeneratingPDF || isExportingCSV)
                        .help(
                            workspace.demoMode
                            ? DemoData.liveOnlyHelp
                            : L("Render the HTML report to PDF via WKWebView")
                        )
                        PNPButton(
                            title: isExportingCSV ? L("Exporting...") : L("Export Inventory CSV"),
                            icon: "doc.text",
                            style: .neutral
                        ) {
                            runExportInventoryCSV()
                        }
                        .disabled(workspace.demoMode || isLoading || isGeneratingPDF || isExportingCSV)
                        .help(
                            workspace.demoMode
                            ? DemoData.liveOnlyHelp
                            : L("Export a wide CSV of all computer inventory")
                        )
                    }
                }
            }
            HStack(spacing: 8) {
                SegmentedControl(
                    selection: $filter,
                    options: [
                        ("All", L("All"), nil),
                        ("xlsx", "xlsx", nil),
                        ("html", "html", nil),
                        ("pdf", "pdf", nil),
                        ("csv", "csv", nil),
                    ]
                )
                Menu {
                    Button("All Profiles") { profileFilter = [] }
                    if !availableProfiles.isEmpty {
                        Divider()
                        ForEach(availableProfiles, id: \.self) { profile in
                            Toggle(profile, isOn: profileSelection(profile))
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(Self.profileFilterLabel(profileFilter))
                            .font(.footnote)
                            .foregroundStyle(Theme.Colors.fg)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 8))
                            .foregroundStyle(Theme.Colors.fgMuted)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Theme.Colors.winBG2, in: RoundedRectangle(cornerRadius: 6))
                }
                .help("Choose which profiles' reports to show")
                Spacer()
            }
            if let err = reportError?.line(for: workspace.profile) {
                Text(err)
                    .font(.footnote)
                    .foregroundStyle(Theme.Colors.danger)
                    .accessibilityLabel("Error: \(err)")
            }
        }
    }

    private var emptyState: some View {
        EmptyStateView(
            systemImage: "doc.badge.plus",
            title: L("No reports yet"),
            message: L("Reports are generated from the Overview screen using jamf-cli snapshots."),
            primaryAction: EmptyStateAction(
                label: L("Go to Overview"),
                icon: "house"
            ) { requestOverviewTab() }
        )
        .frame(maxWidth: .infinity, minHeight: 360)
        .padding(20)
    }

    private var noFilterMatches: some View {
        VStack(spacing: 8) {
            Image(systemName: "line.3.horizontal.decrease.circle")
                .font(.system(size: 24))
                .foregroundStyle(Theme.Colors.fgMuted)
                .accessibilityHidden(true)
            Text("No \(filter) reports found")
                .font(.callout.weight(.medium))
                .foregroundStyle(Theme.Colors.fg)
        }
        .frame(maxWidth: .infinity, minHeight: 360)
    }

    private var summary: some View {
        EqualHeightTileGrid(minTileWidth: 200) {
            StatTile(
                label: L("Total reports"),
                value: isLoading ? "—" : "\(reportStats.count)",
                sub: L("Generated outputs"), fillsHeight: true)
            StatTile(
                label: L("Disk used"),
                value: isLoading ? "—" : FileDisplay.size(reportStats.totalBytes),
                sub: L("xlsx · html · pdf · csv"), fillsHeight: true)
            StatTile(
                label: L("Snapshots archived"),
                value: isLoading ? "—" : "\(snapshotCount)",
                sub: snapshotFamilies.count == 1
                    ? L("1 family") : L("\(snapshotFamilies.count) families"),
                fillsHeight: true)
            StatTile(
                label: L("Auto-archived"),
                value: isLoading ? "—" : "\(reportStats.archivedCount)",
                sub: L("Moved to /archive"), fillsHeight: true)
        }
    }

    /// Lists and measures the library off the main thread; the task is cancelled when the
    /// profile, demo mode or `reloads` changes.
    private var isLoading: Bool { loadedSource != dataSource }

    private var dataSource: String { "\(workspace.demoMode)|\(workspace.profile)" }

    private func reload() async {
        let source = dataSource
        if ScreenLoad.mustClear(loadedSource: loadedSource, current: source) {
            loadedSource = nil
            reports = []
            reportURLs = [:]
            reportStats = ReportLibrary.Stats(count: 0, totalBytes: 0, archivedCount: 0)
            snapshotFamilies = []
            reportsFolder = nil
            selectedReports = []
        }
        if workspace.demoMode {
            // The demo profile's name could match a real workspace on this Mac;
            // demo mode lists the demo's reports and never reads a folder.
            reports = DemoData.generatedReports
            reportStats = DemoData.generatedReportStats
            snapshotFamilies = DemoData.snapshotFamilies(for: DemoData.org.profile)
            reportsFolder = nil
            loadedSource = source
        } else {
            let profile = workspace.profile
            guard let loaded = await ScreenLoad.paint(
                stillCurrent: { profile == workspace.profile && !workspace.demoMode },
                read: {
                    let library = ReportLibrary()
                    return (WorkspacePaths.reportsDir(for: profile, onLine: nil),
                            library.list(profile: profile), library.stats(profile: profile),
                            SnapshotArchiveService().families(profile: profile),
                            library.urls(profile: profile))
                }
            ) else { return }
            (reportsFolder, reports, reportStats, snapshotFamilies, reportURLs) = loaded
            loadedSource = source
        }
        selectedReports = selectedReports.intersection(Set(reports.map(\.id)))
        updateAvailableProfiles()
    }

    private func icon(for name: String) -> String {
        if ReportEngine.isCSVFolderName(ReportEngine.unrecoveredName(name)) { return "folder" }
        return switch URL(fileURLWithPath: name).pathExtension.lowercased() {
        case "xlsx": "tablecells"
        case "html": "safari"
        case "pdf": "doc.richtext"
        case "csv": "doc.text"
        default: "doc"
        }
    }

    private func navigateToOverview() {
        NotificationCenter.default.post(
            name: .navigateToTab,
            object: nil,
            userInfo: ["tab": Tab.overview.rawValue]
        )
    }

    private func requestOverviewTab() {
        NotificationCenter.default.post(name: .requestOverviewTab, object: nil)
    }

    // The generate and export actions run jamf-cli against the selected
    // profile, a fictional one in demo mode; their buttons are disabled there.

    /// Reads the snapshots' freshness off the main actor before the Generate sheet opens, so
    /// its Collect fresh default is right from the first frame instead of flipping when a slow
    /// read lands on a large workspace.
    private func presentGenerate() async {
        let profile = workspace.profile
        let (freshness, protectOnly) = await Task.detached(priority: .userInitiated) {
            (SnapshotFreshness.evaluate(profile: profile),
             EnvironmentProfiles.showsProtectOnlyReport(workspace: profile))
        }.value
        guard profile == workspace.profile, !Task.isCancelled else { return }
        generateFreshness = freshness
        generateProtectOnly = protectOnly
        showGenerate = true
    }

    @MainActor
    private func generatePDFReport() {
        guard !workspace.demoMode, !workspace.reportMustWait() else { return }
        let profile = workspace.profile
        let dateStr = ExportNaming.timestamp()
        let panel = NSSavePanel()
        let stem = ExportNaming.stem(
            for: .pdf, profile: profile, schoolMode: false,
            prefix: ExportNaming.filePrefix(profile: profile))
        panel.nameFieldStringValue = "\(stem)_\(dateStr).pdf"
        panel.allowedContentTypes = [.pdf]
        panel.directoryURL = reportsDirectory
        panel.begin { response in
            guard response == .OK, let dest = panel.url else { return }
            // A collect may have started while the panel was open.
            guard workspace.beginReportRun(for: profile) else { return }
            let outPath = dest.path
            isGeneratingPDF = true
            workspace.globalStatus = "pdf · \(profile)"
            if reportError?.profile == profile { reportError = nil }
            Task {
                defer { workspace.clearRunInProgress(for: profile) }
                let code: Int32
                do {
                    code = try await CLIBridge.holdingGenerate {
                        // A file the panel named is not this run's to copy into Latest.
                        try await bridge.generatePDF(
                            profile: profile, outFile: outPath, copiesLatest: false
                        ) { line in
                            Task { @MainActor in
                                guard self.isGeneratingPDF else { return }
                                workspace.globalStatus = line.text
                            }
                        }
                    }
                } catch {
                    isGeneratingPDF = false
                    workspace.globalStatus = nil
                    workspace.toast = WorkspaceStore.exportFailureToast(
                        error, operation: L("PDF generation"))
                    if !CLIBridgeError.isCollectRefusal(error) {
                        reportError = ProfileSaveNote(
                            profile: profile,
                            line: L("PDF generation failed: \(error.localizedDescription)"))
                    }
                    return
                }
                isGeneratingPDF = false
                workspace.globalStatus = nil
                // Exit 7 is a PDF written without a source it could not read: the file is on disk,
                // so it opens like any other and only its toast says what is missing.
                if CLIBridge.reportWasWritten(exit: code) {
                    workspace.toast = Toast.reportWritten(
                        exit: code, success: L("PDF report generated"),
                        withoutSomeSheets: L("PDF report generated without some data"))
                    SystemActions.open(dest, profile: profile)
                    reloads += 1
                } else {
                    let msg = CLIBridge.explainExit(code, operation: L("PDF report generation"))
                    workspace.toast = Toast(message: msg, style: .danger)
                    reportError = ProfileSaveNote(profile: profile, line: msg)
                }
            }
        }
    }

    @MainActor
    private func runExportInventoryCSV() {
        guard !workspace.demoMode, !workspace.reportMustWait() else { return }
        let profile = workspace.profile
        let dateStr = ExportNaming.timestamp()
        let panel = NSSavePanel()
        let stem = ExportNaming.stem(
            for: .csv, profile: profile, schoolMode: false,
            prefix: ExportNaming.filePrefix(profile: profile))
        panel.nameFieldStringValue = "\(stem)_\(dateStr).csv"
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.directoryURL = reportsDirectory
        panel.begin { response in
            guard response == .OK, let dest = panel.url else { return }
            // A collect may have started while the panel was open.
            guard workspace.beginReportRun(for: profile) else { return }
            let outPath = dest.path
            isExportingCSV = true
            workspace.globalStatus = "inventory-csv · \(profile)"
            if reportError?.profile == profile { reportError = nil }
            Task {
                defer { workspace.clearRunInProgress(for: profile) }
                let code: Int32
                do {
                    code = try await CLIBridge.holdingGenerate {
                        try await bridge.exportInventoryCSV(
                            profile: profile, outFile: outPath, copiesLatest: false
                        ) { line in
                            Task { @MainActor in
                                guard self.isExportingCSV else { return }
                                workspace.globalStatus = line.text
                            }
                        }
                    }
                } catch {
                    isExportingCSV = false
                    workspace.globalStatus = nil
                    workspace.toast = WorkspaceStore.exportFailureToast(
                        error, operation: L("CSV export"))
                    if !CLIBridgeError.isCollectRefusal(error) {
                        reportError = ProfileSaveNote(
                            profile: profile,
                            line: L("Inventory CSV export failed: \(error.localizedDescription)"))
                    }
                    return
                }
                isExportingCSV = false
                workspace.globalStatus = nil
                if code == 0 {
                    workspace.toast = Toast(message: L("Inventory CSV exported"), style: .success)
                    SystemActions.reveal(dest, profile: profile)
                    reloads += 1
                } else {
                    let msg = CLIBridge.explainExit(code, operation: L("Inventory CSV export"))
                    workspace.toast = Toast(message: msg, style: .danger)
                    reportError = ProfileSaveNote(profile: profile, line: msg)
                }
            }
        }
    }

    private func handleSpaceKeyPress() {
        // Quick Look opens the file on disk, which a demo report does not have.
        guard !workspace.demoMode,
              let selectedReport = selectedReports.first,
              let url = reportURLs[selectedReport] else {
            return
        }
        quickLookURL = url
        showQuickLook = true
    }

    private func updateAvailableProfiles() {
        let profileTokens = Set(reports.compactMap { report in
            Self.profile(fromReportFilename: report.name)
        })
        availableProfiles = Array(profileTokens).sorted()
        // A chosen profile with no reports left would hide the whole list.
        profileFilter.formIntersection(profileTokens)
    }

    private func profileSelection(_ profile: String) -> Binding<Bool> {
        Binding(
            get: { profileFilter.contains(profile) },
            set: { on in
                if on { profileFilter.insert(profile) } else { profileFilter.remove(profile) }
            }
        )
    }

    /// The profile in a report's filename, written `<prefix>_<kind>_<profile>_<yyyy-MM-dd>…`
    /// ("jamf_report_meridian-prod_2026-04-24_073305.xlsx"; any `output.file_prefix`, and
    /// the pre-2.12 names with none, through `ExportNaming.reportNameParts`). Everything
    /// between the kind and the last date is the profile, decoded with `ProfileName`, so any
    /// name reads back exactly. Without a date, the first `_` segment is taken.
    /// `ExportNaming` files (`<kind>-<profile>-<yyyy-MM-dd_HHmmss>`) are read only for
    /// the kinds that save into a reports folder: kinds and profiles both have hyphens.
    /// Nil for an unknown prefix or kind, or when no profile precedes the date.
    nonisolated static func profile(fromReportFilename filename: String) -> String? {
        let filename = ReportEngine.unrecoveredName(filename)
        // A CSV folder has no extension to drop, and a dotted profile name must not read as one.
        let stem = ReportEngine.isCSVFolderName(filename)
            ? String(filename.dropLast(ReportEngine.csvFolderSuffix.count))
            : URL(fileURLWithPath: filename).deletingPathExtension().lastPathComponent
        let exportName = #/
            (?: period-report-\d{8}-\d{8} | outreach-stale-devices | patch-compliance
              | audit-findings | devices )
            -(.+)-\d{4}-\d{2}-\d{2}_\d{6}
            /#
        if let match = stem.wholeMatch(of: exportName) {
            return ProfileName.name(fromPathComponent: String(match.1))
        }
        guard let rest = ExportNaming.reportNameParts(stem)?.rest else { return nil }
        let part: Substring
        if let date = rest.matches(of: #/(?:^|_)\d{4}-\d{2}-\d{2}/#).last {
            part = rest[..<date.range.lowerBound]
        } else {
            part = rest.split(separator: "_").first ?? ""
        }
        // "report_20240101" carries a compact date where the profile would be.
        let compactDate = part.count == 8 && part.allSatisfy(\.isNumber)
        guard !part.isEmpty, !compactDate else { return nil }
        return ProfileName.name(fromPathComponent: String(part))
    }
}

extension Notification.Name {
    static let requestOverviewTab = Notification.Name("JamfReports.requestOverviewTab")
}

/// The sortable columns of the Generated table and the value each sorts by. Column ids are fixed
/// English ids: they are also stored (`TableSort.stored`), so a title never stands in.
extension ReportsView {
    enum Column: String, CaseIterable { case filename, type, sheets, devices, size, generated }

    static let sortColumns = Column.allCases.map(\.rawValue)

    /// The library lists newest first, and the table opens in that order.
    static let defaultSort = TableSort<Report>(column: Column.generated.rawValue, order: .reverse)

    /// Size and Generated sort by the byte count and time, not their text. A file that is not a
    /// workbook has no sheet count, and a report with no summary has no device count: both are
    /// dashes in the table, so absent here.
    nonisolated static func sortValue(_ report: Report, _ column: String) -> SortValue? {
        switch Column(rawValue: column) {
        case .filename: SortValue.nonEmpty(report.name)
        case .type: SortValue.nonEmpty(report.source)
        case .sheets: report.hasSheets ? .number(Double(report.sheets)) : nil
        case .devices: report.devices.map { .number(Double($0)) }
        case .size: report.bytes.map { .number(Double($0)) }
        case .generated: report.modified.map { .date($0) }
        case nil: nil
        }
    }
}

#if DEBUG
#Preview("Reports") { sortedPagePreview(ReportsView(), sorts: [:]) }
#Preview("Reports, Jamf School") {
    sortedPagePreview(ReportsView(), sorts: [:], workspace: schoolPreviewWorkspace())
}
#Preview("Reports: HTML only, two reports") {
    sortedPagePreview(ReportsView(filter: "html"), sorts: [:])
}
#Preview("Reports, sorted by sheets") {
    sortedPagePreview(ReportsView(), sorts: ["tableSort.reports": "sheets:desc"])
}
#endif
