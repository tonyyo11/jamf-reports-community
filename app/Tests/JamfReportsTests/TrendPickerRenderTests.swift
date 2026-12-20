import AppKit
import SwiftUI
import XCTest

@testable import JamfReports

/// The grouped Trends picker over the demo workspaces' figures, drawn at the minimum page width
/// and at the window minimum, dark, with a pill that has the real button's dot, label, change and
/// sparkline. `JRC_TREND_FIXTURE_OUT=<folder>` also saves each render as a PNG; the width assertion
/// runs without it. The folder stays off GitHub.
@MainActor
final class TrendPickerRenderTests: XCTestCase {

    private func groups(
        for profile: String
    ) -> [(group: TrendSeries.Metric.Group, metrics: [TrendSeries.Metric])] {
        let workspace = WorkspaceStore(demoMode: true)
        workspace.setProfile(profile)
        return TrendMetricGroups.pickerOffer(
            demoMode: true, demoPlatforms: DemoData.platforms(for: profile), livePlatforms: [],
            available: workspace.availableMetrics,
            offer: { candidates in
                TrendMetricOffer.offered(
                    candidates: candidates, demoMode: true, isSchool: workspace.isSchoolWorkspace,
                    storeOffers: { _ in false }, hasMSCPBandHistory: false,
                    hasPoints: {
                        !TrendDemoSeries.points(for: $0, range: .all, workspace: profile, scope: .whole).isEmpty
                    })
            }
        ).groups
    }

    /// The picker over `store`, the way a live workspace offers it: every figure the store holds.
    static func fixtureGroups(
        _ store: TrendStore
    ) -> [(group: TrendSeries.Metric.Group, metrics: [TrendSeries.Metric])] {
        typealias Metric = TrendSeries.Metric
        return TrendMetricGroups.pickerOffer(
            demoMode: false, demoPlatforms: [], livePlatforms: store.platforms,
            available: Metric.allCases + Metric.mobileMetrics + Metric.protectMetrics
                + Metric.securityCloudMetrics + Metric.serverHealthMetrics
                + Metric.deploymentMetrics + Metric.managementMetrics,
            offer: { candidates in
                TrendMetricOffer.offered(
                    candidates: candidates, demoMode: false, isSchool: false,
                    storeOffers: { store.offers($0) }, hasMSCPBandHistory: false,
                    hasPoints: { !store.points(metric: $0).isEmpty })
            }
        ).groups
    }

    /// Lays the picker out at `width`, dark, with a plain text pill; saves a PNG to `file` when
    /// given. Returns the width the page needs and the height it takes.
    static func render(
        _ groups: [(group: TrendSeries.Metric.Group, metrics: [TrendSeries.Metric])],
        width: CGFloat, language: String? = nil, to file: URL? = nil,
        series: @escaping (TrendSeries.Metric) -> [Double] = { _ in [40, 42, 41, 45, 47] }
    ) throws -> CGSize {
        let inputs = MetricLabelInputs(
            benchmarkLabel: nil, edrAgentName: nil, complianceIsProxy: false, staleDays: 30)
        let page = TrendsMetricPicker(groups: groups) { metric in
            // The real button's parts: dot, label, change and sparkline, at its padding.
            let values = series(metric)
            HStack(spacing: 8) {
                Circle().frame(width: 6, height: 6)
                Text(metric.displayLabel(inputs)).font(.footnote.weight(.medium))
                Text(TrendsView.pillDeltaText(metric: metric, series: values, format: .standard))
                    .font(Theme.Fonts.mono(10.5, weight: .semibold))
                if values.count >= 2 { Sparkline(values: values).frame(width: 40, height: 18) }
            }
            .frame(minHeight: 18)
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
        }
        .padding(Theme.Metrics.pagePadH)
        .frame(width: width, alignment: .topLeading)
        .environment(\.colorScheme, .dark)
        .environment(\.locale, Locale(identifier: language ?? "en"))
        .background(Theme.Colors.winBG)
        let controller = NSHostingController(rootView: AnyView(page))
        controller.sizingOptions = []
        let host = controller.view
        host.frame = NSRect(x: 0, y: 0, width: width, height: 2000)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.contentViewController = controller
        host.layoutSubtreeIfNeeded()
        let size = controller.sizeThatFits(
            in: NSSize(width: width, height: .greatestFiniteMagnitude))
        host.frame = NSRect(x: 0, y: 0, width: width, height: ceil(size.height))
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        if let file, let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
            host.cacheDisplay(in: host.bounds, to: rep)
            try rep.representation(using: .png, properties: [:])?.write(to: file)
        }
        window.contentViewController = nil
        return size
    }

    private static func outputFolder() throws -> URL? {
        guard let path = ProcessInfo.processInfo.environment["JRC_TREND_FIXTURE_OUT"] else {
            return nil
        }
        let out = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        return out
    }

    func testPickerFitsAtBothWidths() throws {
        let out = try Self.outputFolder()
        let minimum = PageScaffold<EmptyView>.minSupportedWidth
        for (name, profile) in [("pro", DemoData.org.profile), ("school", DemoData.schoolWorkspace)] {
            let groups = groups(for: profile)
            XCTAssertGreaterThan(groups.count, 1, name)
            for width in [minimum, 960] {
                let size = try Self.render(groups, width: width, to: out.map {
                    $0.appendingPathComponent("trend-picker-\(name)-\(Int(width)).png")
                })
                XCTAssertLessThanOrEqual(size.width, width + 1, "\(name) at \(Int(width))")
            }
        }
    }

    /// The fixture history: a late-starting platform, an early island and a platform with a run
    /// of no devices, so every kind of heading the picker draws is on the page.
    func testFixturePickerFitsAtBothWidths() throws {
        let out = try Self.outputFolder()
        let store = TrendStore(summaries: TrendFixtureHistory.summaries(), range: .all)
        let groups = Self.fixtureGroups(store)
        XCTAssertGreaterThan(groups.count, 4)
        for width in [PageScaffold<EmptyView>.minSupportedWidth, 960] {
            let size = try Self.render(
                groups, width: width,
                to: out?.appendingPathComponent("trend-picker-fixture-en-\(Int(width)).png"),
                series: { store.points(metric: $0).map(\.value) })
            XCTAssertLessThanOrEqual(size.width, width + 1, "fixture at \(Int(width))")
        }
    }
}
