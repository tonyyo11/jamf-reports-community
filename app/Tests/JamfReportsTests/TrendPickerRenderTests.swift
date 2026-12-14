import AppKit
import SwiftUI
import XCTest

@testable import JamfReports

/// The grouped Trends picker over the demo workspaces' figures, drawn at the minimum page width
/// and at the window minimum, dark, with a plain text pill. Opt-in: `JRC_TREND_FIXTURE_OUT=<folder>`
/// saves each render as a PNG and the test is skipped without it. The folder stays off GitHub.
@MainActor
final class TrendPickerRenderTests: XCTestCase {

    private func groups(
        for profile: String
    ) -> [(group: TrendSeries.Metric.Group, metrics: [TrendSeries.Metric])] {
        let workspace = WorkspaceStore(demoMode: true)
        workspace.setProfile(profile)
        let platforms = DemoData.platforms(for: profile)
        let hasPoints: (TrendSeries.Metric) -> Bool = {
            !TrendDemoSeries.points(for: $0, range: .all, workspace: profile).isEmpty
        }
        let offered = TrendMetricOffer.offered(
            candidates: workspace.availableMetrics + TrendMetricGroups.platformLines(for: platforms),
            demoMode: true, isSchool: workspace.isSchoolWorkspace, storeOffers: { _ in false },
            hasMSCPBandHistory: false, hasPoints: hasPoints)
        return TrendMetricGroups.grouped(offered, platforms: platforms)
    }

    func testPickerFitsAtBothWidths() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let folder = environment["JRC_TREND_FIXTURE_OUT"] else {
            throw XCTSkip("set JRC_TREND_FIXTURE_OUT=<folder> to render the picker")
        }
        let out = URL(fileURLWithPath: folder, isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let minimum = PageScaffold<EmptyView>.minSupportedWidth
        let inputs = MetricLabelInputs(
            benchmarkLabel: nil, edrAgentName: nil, complianceIsProxy: false, staleDays: 30)
        for (name, profile) in [("pro", DemoData.org.profile), ("school", DemoData.schoolWorkspace)] {
            let groups = groups(for: profile)
            XCTAssertGreaterThan(groups.count, 1, name)
            for width in [minimum, 960] {
                let page = TrendsMetricPicker(groups: groups) { metric in
                    Text(metric.displayLabel(inputs))
                        .font(.footnote.weight(.medium))
                        .padding(.horizontal, 12).padding(.vertical, 8)
                        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
                }
                .padding(Theme.Metrics.pagePadH)
                .frame(width: width, alignment: .topLeading)
                .environment(\.colorScheme, .dark)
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
                XCTAssertLessThanOrEqual(size.width, width + 1, "\(name) at \(Int(width))")
                host.frame = NSRect(x: 0, y: 0, width: width, height: ceil(size.height))
                host.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.2))
                if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                    host.cacheDisplay(in: host.bounds, to: rep)
                    try rep.representation(using: .png, properties: [:])?.write(
                        to: out.appendingPathComponent("trend-picker-\(name)-\(Int(width)).png"))
                }
                window.contentViewController = nil
            }
        }
    }
}
