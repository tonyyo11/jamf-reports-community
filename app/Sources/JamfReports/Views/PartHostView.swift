import SwiftUI

/// The page behind the Security row: the selected part (Posture, Jamf Protect or Jamf Security
/// Cloud), with a switcher above it when two or more parts are visible. It keeps no selection of
/// its own: the selected part is `ContentView`'s `tab`, so a link that lands while Security is on
/// screen moves the page. It loads the device store the parts read, once, for all of them.
struct PartHostView: View {
    @Binding var selection: Tab
    @Environment(WorkspaceStore.self) private var workspace
    @AppStorage("hiddenTabs") private var hiddenTabsRaw: String = ""

    init(selection: Binding<Tab>) {
        self._selection = selection
    }

    var body: some View {
        page
            .task(id: workspace.overviewHealthLoadKey) {
                if needsStore { await workspace.loadFleetDevices() }
            }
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

    private var header: AnyView? {
        Self.switcherParts(visibleParts: visibleParts).map { parts in
            AnyView(SegmentedControl(
                selection: $selection,
                options: parts.map { ($0, Self.segmentLabel($0), nil) }))
        }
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

    /// Whether the parts read the device store, so the host loads it: Jamf Protect with an
    /// inventory to match against, and Jamf Security Cloud. Posture reads its own snapshot.
    /// `composition` is not read yet; the coverage row's condition will use it.
    nonisolated static func needsStore(
        parts: [Tab], products: EnvironmentProducts, composition: EnvironmentComposition
    ) -> Bool {
        let hasInventory = products.has(.jamfPro) || products.has(.jamfSchool)
        return parts.contains(.securityCloud)
            || (parts.contains(.protectDashboard) && hasInventory)
    }

    private var needsStore: Bool {
        Self.needsStore(
            parts: visibleParts, products: workspace.environmentProducts,
            composition: workspace.environmentComposition)
    }
}
