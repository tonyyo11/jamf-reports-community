import SwiftUI

/// Standard scrollable page chrome.
///
/// Centralises the page-padding block that was copy-pasted into ~27 dashboard
/// views: a `ScrollView` wrapping a leading-aligned `VStack` padded with the
/// shared `Theme.Metrics.page*` constants. The header (`PageHeader`) scrolls
/// with the content, matching the long-standing behaviour of every dashboard; a part's
/// switcher (`partHeader`) is pinned above the scroll instead, and what the host puts under
/// it (`partLead`: Security's coverage row, a notice) scrolls with the page.
///
/// Minimum supported content width is `PageScaffold.minSupportedWidth`; callers
/// must verify their content does not clip below it.
///
/// Usage:
/// ```swift
/// PageScaffold {
///     PageHeader(kicker: "Operations", title: "Patch Compliance")
///     if !workspace.demoMode { StaleDataBanner(source: snapshot.cacheSource) }
///     kpiGrid
///     patchTitlesCard
/// }
/// ```
@MainActor
struct PageScaffold<Content: View>: View {
    /// Narrowest content width the dashboards are expected to render at without
    /// clipping. Layout changes touching this component should be verified here.
    nonisolated static var minSupportedWidth: CGFloat { 640 }

    /// The gap between the stacked blocks, and under a pinned part header, unless a page asks for
    /// another spacing.
    private static var defaultSpacing: CGFloat { 20 }

    private let spacing: CGFloat
    private let content: Content
    @Environment(\.partHeader) private var partHeader
    @Environment(\.partLead) private var partLead

    /// - Parameters:
    ///   - spacing: Vertical spacing between stacked content blocks. Defaults to
    ///     20, the value every migrated dashboard used.
    ///   - content: The page body, including its `PageHeader`.
    init(spacing: CGFloat = PageScaffold.defaultSpacing, @ViewBuilder content: () -> Content) {
        self.spacing = spacing
        self.content = content()
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: spacing) {
                // Cleared for what the page draws: a sheet or a nested page is not the part.
                if let partLead { partLead.environment(\.partLead, nil) }
                content.environment(\.partHeader, nil).environment(\.partLead, nil)
            }
            .padding(EdgeInsets(
                // Under the pinned switcher the gap is the same on every part, not the page's own
                // tighter spacing (Report History 16, Run History 14), so kickers line up.
                top: partHeader == nil ? Theme.Metrics.pagePadTop : Self.defaultSpacing,
                leading: Theme.Metrics.pagePadH,
                bottom: Theme.Metrics.pagePadBottom,
                trailing: Theme.Metrics.pagePadH
            ))
        }
        // The part's switcher stays put while a long page scrolls under it.
        .safeAreaInset(edge: .top, spacing: 0) {
            if let partHeader {
                partHeader
                    .padding(.horizontal, Theme.Metrics.pagePadH)
                    .padding(.top, Theme.Metrics.pagePadTop)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.Colors.winBG)
            }
        }
    }
}

private struct PartLeadKey: EnvironmentKey {
    static var defaultValue: AnyView? { nil }
}

private struct PartHeaderKey: EnvironmentKey {
    // A computed default: `AnyView` is not `Sendable`, so a stored static would not compile.
    static var defaultValue: AnyView? { nil }
}

extension EnvironmentValues {
    /// What `PartHostView` pins above the page of the part it shows (the switcher). Nil for a
    /// page drawn on its own or a host with one visible part.
    var partHeader: AnyView? {
        get { self[PartHeaderKey.self] }
        set { self[PartHeaderKey.self] = newValue }
    }

    /// What `PartHostView` draws at the head of the part's scrolling content, under the pinned
    /// switcher (Security's coverage row, or the workspace's notice for the part).
    var partLead: AnyView? {
        get { self[PartLeadKey.self] }
        set { self[PartLeadKey.self] = newValue }
    }
}

#if DEBUG
#Preview("Part header pinned over a long page") {
    PageScaffold {
        ForEach(0..<40, id: \.self) { row in Text(verbatim: "Row \(row)") }
    }
    .environment(\.partHeader, AnyView(
        SegmentedControl(
            selection: .constant("A"), options: [("A", "Posture", nil), ("B", "Benchmarks", nil)])))
    .preferredColorScheme(.dark)
    .frame(width: PageScaffold<EmptyView>.minSupportedWidth, height: 400)
}
#endif
