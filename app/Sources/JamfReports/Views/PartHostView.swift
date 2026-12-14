import SwiftUI

/// The page behind the Security row: the selected part (Posture, Jamf Protect or Jamf Security
/// Cloud), with a switcher above it when two or more parts are visible. It keeps no selection of
/// its own: the selected part is `ContentView`'s `tab`, so a link that lands while Security is on
/// screen moves the page. It loads the device store the parts read, once, for all of them, and
/// draws the coverage row above whichever part is selected.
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
            .task(id: workspace.overviewHealthLoadKey) {
                if needsStore { await workspace.loadFleetDevices() }
            }
            .task(id: coverageKey) { await loadCoverage() }
            .onReceive(NotificationCenter.default.publisher(for: .refreshActiveTab)) { _ in
                if needsStore { Task { await workspace.loadFleetDevices() } }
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
        case .securityPosture: SecurityPostureView(header: header)
        case .protectDashboard: ProtectView(header: header)
        case .securityCloud: SecurityCloudPartView(header: header)
        default: EmptyView()
        }
    }

    /// The switcher when two or more parts are visible, then the coverage row when it is
    /// expected, else the line the workspace's notice gives this part; nil when none is drawn.
    private var header: AnyView? {
        let switcher = Self.switcherParts(visibleParts: visibleParts)
        let products = workspace.environmentProducts
        let row = rowExpected && (coverage?.hasLine ?? true)
        let notice = rowExpected ? nil : SecurityCoverage.notice(
            in: .part(shown ?? selection), products: products)
        guard switcher != nil || row || notice != nil else { return nil }
        return AnyView(VStack(alignment: .leading, spacing: 12) {
            if let switcher {
                SegmentedControl(
                    selection: $selection,
                    options: switcher.map { ($0, Self.segmentLabel($0), nil) })
            }
            if row {
                SecurityCoverageRow(
                    coverage: coverage,
                    notice: SecurityCoverage.notice(in: .row, products: products))
            }
            if let notice {
                Text(notice.text)
                    .font(.caption)
                    .foregroundStyle(Theme.Text.tertiary(contrast))
            }
        })
    }

    // MARK: - Coverage

    private var rowExpected: Bool {
        SecurityCoverage.rowExpected(
            products: workspace.environmentProducts, composition: workspace.environmentComposition)
    }

    /// Changes when the workspace does, and when the store lands different devices.
    private var coverageKey: String {
        let store = workspace.fleetDevices
        return "\(workspace.demoMode)|\(workspace.profile)|\(store.revision)"
            + "|\(store.state == .loaded)|\(rowExpected)"
    }

    /// Counts the layers off the main actor and keeps the result while the same workspace stays
    /// open, so a refresh redraws the last figures until the new ones land.
    private func loadCoverage() async {
        let source = "\(workspace.demoMode)|\(workspace.profile)"
        if coverageSource != source { coverage = nil }
        let store = workspace.fleetDevices
        guard rowExpected, store.state == .loaded else { coverage = nil; return }
        let products = workspace.environmentProducts
        let inputs = (
            devices: store.devices, counted: SecurityCoverage.countedLayers(products: products),
            inventory: products.isSchool
                ? ProtectProCorrelation.Inventory.jamfSchool : .jamfPro,
            protect: store.protectCorrelation, securityCloud: store.securityCloudCorrelation,
            withheld: store.layerWithheld,
            dates: SecurityCoverage.Dates(
                inventory: store.collected[products.isSchool ? .jamfSchool : .jamfProComputer],
                protect: store.layerDates[.protect],
                securityCloud: store.layerDates[.securityCloud]))
        let key = coverageKey
        guard let result = await ScreenLoad.paint(
            stillCurrent: { key == coverageKey },
            read: {
                SecurityCoverage.compute(
                    devices: inputs.devices, counted: inputs.counted, inventory: inputs.inventory,
                    protect: inputs.protect, securityCloud: inputs.securityCloud,
                    withheld: inputs.withheld, dates: inputs.dates,
                    // The change log keeps no layer history yet, so the caption says so.
                    layerHistory: [])
            }
        ) else { return }
        coverage = result
        coverageSource = source
    }

    // MARK: - Pure decisions

    /// The parts the switcher draws, or nil when it draws nothing: fewer than two parts need
    /// no switcher.
    nonisolated static func switcherParts(visibleParts: [Tab]) -> [Tab]? {
        visibleParts.count < 2 ? nil : visibleParts
    }

    /// The segment's name: the part's own label, "Posture" for Security Posture.
    nonisolated static func segmentLabel(_ part: Tab) -> String {
        part == .securityPosture ? L("Posture") : part.label
    }

    /// Whether the parts read the device store, so the host loads it: the coverage row, which is
    /// a function of the workspace and so cannot wait on the store it feeds; Jamf Protect with an
    /// inventory to match against; and Jamf Security Cloud. Posture reads its own snapshot.
    nonisolated static func needsStore(
        parts: [Tab], products: EnvironmentProducts, composition: EnvironmentComposition
    ) -> Bool {
        let hasInventory = products.has(.jamfPro) || products.has(.jamfSchool)
        return SecurityCoverage.rowExpected(products: products, composition: composition)
            || parts.contains(.securityCloud)
            || (parts.contains(.protectDashboard) && hasInventory)
    }

    private var needsStore: Bool {
        Self.needsStore(
            parts: visibleParts, products: workspace.environmentProducts,
            composition: workspace.environmentComposition)
    }
}
