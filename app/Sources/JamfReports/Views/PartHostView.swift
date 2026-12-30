import SwiftUI

/// The page behind a host row (Security, Compliance, Patch & OS Updates, Report History): the
/// selected part, with a switcher above it when two or more parts are visible. It keeps no
/// selection of its own: the selected part is `ContentView`'s `tab`, so a link that lands while
/// the host is on screen moves the page. For Security it also loads the device store the parts
/// read, once, for all of them, and draws the coverage row above whichever part is selected;
/// the other hosts' parts load their own data.
struct PartHostView: View {
    @Binding var selection: Tab
    @Environment(WorkspaceStore.self) private var workspace
    @Environment(\.colorSchemeContrast) private var contrast
    @AppStorage("hiddenTabs") private var hiddenTabsRaw: String = ""
    /// The last coverage `compute` returned, and the workspace and store revision it was for.
    @State private var coverage: SecurityCoverage.Result?
    @State private var coverageSource: String?

    init(selection: Binding<Tab>) {
        self._selection = selection
    }

    var body: some View {
        page
            .environment(\.partHeader, header)
            .environment(\.partLead, lead)
            .task(id: workspace.overviewHealthLoadKey) {
                if needsStore { await workspace.loadFleetDevices() }
            }
            .task(id: coverageKey) { await loadCoverage() }
            .onReceive(NotificationCenter.default.publisher(for: .refreshActiveTab)) { _ in
                if needsStore { Task { await workspace.loadFleetDevices(refresh: true) } }
            }
    }

    // MARK: - Parts

    private var visibility: TabVisibility { workspace.tabVisibility(hiddenRaw: hiddenTabsRaw) }

    private var visibleParts: [Tab] {
        let visibility = visibility
        return selection.host.parts.filter { visibility.isVisible($0) }
    }

    /// The part on screen. The host itself is never stored in `tab`; a test that hands it in
    /// gets the host's default part.
    private var shown: Tab? {
        selection.parts.isEmpty ? selection : Tab.defaultPart(
            of: selection, visibility: visibility, composition: workspace.environmentComposition)
    }

    @ViewBuilder
    private var page: some View {
        switch shown {
        case .securityPosture: SecurityPostureView()
        case .protectDashboard: ProtectView()
        case .securityCloud: SecurityCloudPartView()
        case .compliancePosture: CompliancePostureView()
        case .complianceBenchmarks: ComplianceBenchmarksView()
        case .patch: PatchView()
        case .updates: UpdatesView()
        case .reports: ReportsView()
        case .runs: RunsView()
        default: EmptyView()
        }
    }

    private var isSecurity: Bool { selection.host == .security }

    /// What `headerChoice` picks, for the header and the lead below.
    private var choice: HeaderChoice {
        let products = workspace.environmentProducts
        return isSecurity ? Self.headerChoice(
            visibleParts: visibleParts, shown: shown ?? selection, products: products,
            composition: workspace.environmentComposition, coverage: coverage)
            : HeaderChoice(
                switcher: Self.switcherParts(visibleParts: visibleParts), row: false, notice: nil)
    }

    /// The switcher when two or more parts are visible: the only thing pinned above the scroll,
    /// so a short window keeps its room for the page. Nil when none is drawn.
    private var header: AnyView? {
        guard let switcher = choice.switcher else { return nil }
        return AnyView(
            SegmentedControl(
                selection: $selection,
                options: switcher.map { ($0, Self.segmentLabel($0), nil) },
                spokenLabel: Self.spokenLabel)
                .accessibilityElement(children: .contain)
                .accessibilityLabel(L("Sections")))
    }

    /// Security's coverage row, else the line the workspace's notice gives this part; it scrolls
    /// with the page. Nil when none is drawn.
    private var lead: AnyView? {
        let products = workspace.environmentProducts
        let choice = choice
        guard choice.row || choice.notice != nil else { return nil }
        return AnyView(VStack(alignment: .leading, spacing: 12) {
            if choice.row {
                SecurityCoverageRow(
                    coverage: coverage,
                    notice: SecurityCoverage.notice(in: .row, products: products))
            }
            if let notice = choice.notice {
                Text(notice.text)
                    .font(.caption)
                    .foregroundStyle(Theme.Text.tertiary(contrast))
            }
        })
    }

    // MARK: - Coverage

    private var rowExpected: Bool {
        isSecurity && SecurityCoverage.rowExpected(
            products: workspace.environmentProducts, composition: workspace.environmentComposition)
    }

    /// Changes when the workspace does, and when the store lands different devices.
    private var coverageKey: String {
        let store = workspace.fleetDevices
        return "\(workspace.demoMode)|\(workspace.profile)"
            + "|\(store.revision)"
            + "|\(store.state == .loaded)|\(rowExpected)"
    }

    /// Counts the layers off the main actor and keeps the result while the same workspace stays
    /// open, so a refresh redraws the last figures until the new ones land.
    private func loadCoverage() async {
        let source = "\(workspace.demoMode)|\(workspace.profile)"
        let store = workspace.fleetDevices
        coverage = Self.coverageKept(
            coverage, loadedSource: coverageSource, source: source,
            rowExpected: rowExpected, storeLoaded: store.state == .loaded)
        guard rowExpected, store.state == .loaded else { return }
        let products = workspace.environmentProducts
        let inputs = (
            devices: store.devices, counted: SecurityCoverage.countedLayers(products: products),
            inventory: products.isSchool
                ? ProtectProCorrelation.Inventory.jamfSchool : .jamfPro,
            protect: store.protectCorrelation, securityCloud: store.securityCloudCorrelation,
            securityCloudRead: store.securityCloudRead, profile: workspace.profile,
            demoMode: workspace.demoMode,
            withheld: store.layerWithheld, scope: store.fleetScope,
            dates: SecurityCoverage.Dates(
                inventory: store.collected[products.isSchool ? .jamfSchool : .jamfProComputer],
                protect: store.layerDates[.protect],
                securityCloud: store.layerDates[.securityCloud]))
        let key = coverageKey
        let fresh = await ScreenLoad.paint(
            stillCurrent: { key == coverageKey },
            read: {
                let matches = Self.coverageMatches(
                    stored: (inputs.protect, inputs.securityCloud), counted: inputs.counted,
                    inventory: inputs.inventory, profile: inputs.profile,
                    demoMode: inputs.demoMode, scope: inputs.scope, withheld: inputs.withheld,
                    protectRows: {
                        inputs.demoMode ? DemoData.protectSnapshot.computers
                            : ProtectDashboardService.load(profile: inputs.profile).computers
                    },
                    securityCloudRead: inputs.securityCloudRead)
                return SecurityCoverage.compute(
                    devices: inputs.devices, counted: inputs.counted, inventory: inputs.inventory,
                    protect: matches.protect, securityCloud: matches.securityCloud,
                    withheld: inputs.withheld, dates: inputs.dates,
                    // The change log keeps no layer history yet, so the caption says so.
                    layerHistory: [], scope: inputs.scope)
            }
        )
        coverage = Self.coverageAfterRead(current: coverage, fresh: fresh)
        if fresh != nil { coverageSource = source }
    }

    // MARK: - Pure decisions

    /// The matches the row counts. With the switch on they are the ones the Protect and Security
    /// Cloud screens below it show and the summary records, over the kept devices on both
    /// sides; the store's own count every device. A match that cannot be rebuilt (no inventory
    /// to read) stays the store's. A withheld layer has no match to rebuild, as in the store.
    /// `protectRows` is read only when a Protect match is rebuilt.
    nonisolated static func coverageMatches(
        stored: (protect: ProtectProCorrelation?, securityCloud: SecurityCloudCorrelation?),
        counted: Set<SecurityLayer>, inventory: ProtectProCorrelation.Inventory, profile: String,
        demoMode: Bool, scope: FleetScope, withheld: [SecurityLayer: Int],
        protectRows: () -> [ProtectComputerRow], securityCloudRead: SecurityRiskRead?
    ) -> (protect: ProtectProCorrelation?, securityCloud: SecurityCloudCorrelation?) {
        guard scope.excludesUnmanaged else { return stored }
        let protect = counted.contains(.protect) && withheld[.protect] == nil
            ? ProtectProCorrelation.load(
            protect: protectRows(), profile: profile, demoMode: demoMode,
            school: inventory == .jamfSchool, scope: scope) : nil
        let securityCloud = counted.contains(.securityCloud) && withheld[.securityCloud] == nil
            ? SecurityCloudPartModel.correlationUnderScope(
                read: securityCloudRead, profile: profile, demoMode: demoMode, scope: scope)
            : nil
        return (protect ?? stored.protect, securityCloud ?? stored.securityCloud)
    }

    /// What the header above the selected part draws.
    struct HeaderChoice: Equatable {
        let switcher: [Tab]?
        let row: Bool
        /// The line under the switcher: only where no row is expected.
        let notice: SecurityCoverage.Notice?
    }

    /// The row shows when it is expected and the last result has a line to draw (no result yet
    /// shows its loading state); the part's notice shows only when no row is expected.
    nonisolated static func headerChoice(
        visibleParts: [Tab], shown: Tab, products: EnvironmentProducts,
        composition: EnvironmentComposition, coverage: SecurityCoverage.Result?
    ) -> HeaderChoice {
        let expected = SecurityCoverage.rowExpected(products: products, composition: composition)
        return HeaderChoice(
            switcher: switcherParts(visibleParts: visibleParts),
            row: expected && (coverage?.hasLine ?? true),
            notice: expected ? nil : SecurityCoverage.notice(in: .part(shown), products: products))
    }

    /// The result to show before a read: the last one only while the same workspace stays open,
    /// the row is expected and the store is loaded.
    nonisolated static func coverageKept(
        _ current: SecurityCoverage.Result?, loadedSource: String?, source: String,
        rowExpected: Bool, storeLoaded: Bool
    ) -> SecurityCoverage.Result? {
        rowExpected && storeLoaded && !ScreenLoad.mustClear(
            loadedSource: loadedSource, current: source) ? current : nil
    }

    /// A read that ended stale or cancelled (`fresh` nil) leaves the result on screen alone.
    nonisolated static func coverageAfterRead(
        current: SecurityCoverage.Result?, fresh: SecurityCoverage.Result?
    ) -> SecurityCoverage.Result? {
        fresh ?? current
    }

    /// The parts the switcher draws, or nil when it draws nothing: fewer than two parts need
    /// no switcher.
    nonisolated static func switcherParts(visibleParts: [Tab]) -> [Tab]? {
        visibleParts.count < 2 ? nil : visibleParts
    }

    /// The segment's name: the part's label without the word the host already says. Posture
    /// (Security) and Posture (Compliance) both read "Posture"; the spoken label stays the
    /// part's full one.
    nonisolated static func segmentLabel(_ part: Tab) -> String {
        switch part {
        case .securityPosture, .compliancePosture: L("Posture")
        case .complianceBenchmarks: L("Benchmarks")
        case .patch: L("Patch")
        case .reports: L("Generated")
        default: part.label
        }
    }

    /// What VoiceOver says for a segment: the part's full name, and "Generated reports" where
    /// the drawn "Generated" alone does not say what is generated.
    nonisolated static func spokenLabel(_ part: Tab) -> String {
        part == .reports ? L("Generated reports") : part.label
    }

    /// Whether the parts read the device store, so the host loads it: the coverage row, which is
    /// a function of the workspace and so cannot wait on the store it feeds; Jamf Protect with an
    /// inventory to match against; and Jamf Security Cloud. Posture reads its own snapshot.
    nonisolated static func needsStore(
        parts: [Tab], products: EnvironmentProducts, composition: EnvironmentComposition
    ) -> Bool {
        let hasInventory = SecurityCoverage.hasInventory(products)
        return SecurityCoverage.rowExpected(products: products, composition: composition)
            || parts.contains(.securityCloud)
            || (parts.contains(.protectDashboard) && hasInventory)
    }

    private var needsStore: Bool {
        isSecurity && Self.needsStore(
            parts: visibleParts, products: workspace.environmentProducts,
            composition: workspace.environmentComposition)
    }
}

#if DEBUG
#Preview("Host: Compliance, switcher") {
    pagePreview(PartHostView(selection: .constant(.compliancePosture)))
}

#Preview("Host: Patch & OS Updates, switcher") {
    pagePreview(PartHostView(selection: .constant(.patch)))
}

#Preview("Host: Report History, switcher") {
    pagePreview(PartHostView(selection: .constant(.reports)))
}

#Preview("Host: Report History, Run History") {
    pagePreview(PartHostView(selection: .constant(.runs)))
}

#Preview("Host: Security, switcher") {
    pagePreview(PartHostView(selection: .constant(.securityPosture)))
}
#endif
