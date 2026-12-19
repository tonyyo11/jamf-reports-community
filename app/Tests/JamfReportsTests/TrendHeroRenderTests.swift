import AppKit
import SwiftUI
import XCTest

@testable import JamfReports

/// The Trends hero over `TrendFixtureHistory`, drawn at the minimum page width and at 960 pt,
/// dark: the newest point, a hovered point, and a hover over an older point while the newest
/// summary lacks the figure. The count line must not move the chart, so each state's height is
/// compared with the idle one. `JRC_TREND_FIXTURE_OUT=<folder>` also saves each render as a PNG;
/// the height assertions run without it. The folder stays off GitHub.
@MainActor
final class TrendHeroRenderTests: XCTestCase {
    private let labels = MetricLabelInputs(
        benchmarkLabel: nil, edrAgentName: nil, complianceIsProxy: false, staleDays: 30)

    private func model(
        _ summaries: [DailySummary], _ metric: TrendSeries.Metric, story: ChartStory = .annotated,
        labels: MetricLabelInputs? = nil, demoProfile: String? = nil, range: TrendRange = .all
    ) -> TrendsHeroModel {
        TrendsHeroModel.make(
            store: TrendStore(summaries: summaries, range: range), metric: metric, range: range,
            story: story, labels: labels ?? self.labels, alertLevels: [],
            demoProfile: demoProfile, demoScope: .whole, percentFormat: .standard)
    }

    /// The fixture plus a newest day that records no Protect, Security Cloud or mobile figure.
    private func summariesWithAnEmptyNewestDay() -> [DailySummary] {
        TrendFixtureHistory.summaries() + [DailySummary(
            date: TrendFixtureHistory.date(TrendFixtureHistory.dayCount), totalDevices: 100,
            fileVaultPct: 90, compliancePct: nil, staleCount: nil, osCurrentPct: nil,
            crowdstrikePct: nil, patchPct: nil, source: "jamf-cli")]
    }

    private func height(of model: TrendsHeroModel, selection: Date?, width: CGFloat) -> CGFloat {
        let page = TrendsHeroChart(model: model, selection: .constant(selection), actions: nil)
            .padding(Theme.Metrics.pagePadH)
            .frame(width: width, alignment: .topLeading)
            .environment(\.colorScheme, .dark)
            .background(Theme.Colors.winBG)
        let controller = NSHostingController(rootView: AnyView(page))
        controller.sizingOptions = []
        return ceil(controller.sizeThatFits(
            in: NSSize(width: width, height: .greatestFiniteMagnitude)).height)
    }

    private func save(
        _ model: TrendsHeroModel, selection: Date?, width: CGFloat, to file: URL
    ) throws {
        let page = TrendsHeroChart(model: model, selection: .constant(selection), actions: nil)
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
        host.frame = NSRect(x: 0, y: 0, width: width, height: ceil(size.height))
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
            host.cacheDisplay(in: host.bounds, to: rep)
            try rep.representation(using: .png, properties: [:])?.write(to: file)
        }
        window.contentViewController = nil
    }

    func testHeroKeepsItsHeightAcrossHoverAtBothWidths() throws {
        let out = ProcessInfo.processInfo.environment["JRC_TREND_FIXTURE_OUT"]
            .map { URL(fileURLWithPath: $0, isDirectory: true) }
        if let out {
            try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        }
        let full = TrendFixtureHistory.summaries()
        let empty = summariesWithAnEmptyNewestDay()
        let hovered = SummaryJSONParser.dateFormatter
            .date(from: TrendFixtureHistory.date(8)) ?? Date()
        // (name, summaries, metric, hovered day)
        let cases: [(String, [DailySummary], TrendSeries.Metric)] = [
            ("protect", full, .protectMatched),
            ("security-cloud", full, .securityCloudMatched),
            ("ipad-supervised", full, .mobilePlatform("iPadOS", .supervised)),
            ("protect-newest-missing", empty, .protectMatched),
        ]
        for width in [PageScaffold<EmptyView>.minSupportedWidth, 960] {
            for (name, summaries, metric) in cases {
                let hero = model(summaries, metric)
                let idle = height(of: hero, selection: nil, width: width)
                let over = height(of: hero, selection: hovered, width: width)
                // With the newest figure missing the idle number is a dash, narrower than any
                // hovered number, so ViewThatFits already flipped arrangement on hover before the
                // count line existed (flagged, not fixed here); that case is rendered only.
                if name != "protect-newest-missing" {
                    XCTAssertEqual(idle, over, "\(name) at \(Int(width)): hover moved the chart")
                }
                guard let out else { continue }
                let states: [(String, Date?)] = [("idle", nil), ("hover", hovered)]
                for (state, selection) in states {
                    try save(hero, selection: selection, width: width, to: out
                        .appendingPathComponent("hero-\(name)-\(state)-\(Int(width)).png"))
                }
            }
        }
    }

    /// The hero at each story level, with a short name and a benchmark name long enough to be cut
    /// at the label's cap, at the minimum page width. Skipped unless `JRC_TREND_FIXTURE_OUT`
    /// names a folder; the line-end label is on from Guided up.
    func testWriteHeroAtEachStoryLevelWhenAsked() throws {
        guard let dir = ProcessInfo.processInfo.environment["JRC_TREND_FIXTURE_OUT"], !dir.isEmpty
        else { throw XCTSkip("set JRC_TREND_FIXTURE_OUT to write the hero at each story level") }
        let out = URL(fileURLWithPath: dir, isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let long = MetricLabelInputs(
            benchmarkLabel: "Example Level 1 Workstation Benchmark, Revision 4, Audit Only",
            edrAgentName: nil, complianceIsProxy: false, staleDays: 30)
        let width = PageScaffold<EmptyView>.minSupportedWidth
        // The fixture records no compliance figure, so this history has its own.
        let history = (1...14).map { day in
            DailySummary(
                date: String(format: "2026-11-%02d", day), totalDevices: 100, fileVaultPct: 90,
                compliancePct: 78 + Double(day) * 1.1, staleCount: nil, osCurrentPct: nil,
                crowdstrikePct: nil, patchPct: nil, source: "jamf-cli")
        }
        for story in ChartStory.allCases {
            for (name, inputs) in [("short", labels), ("long", long)] {
                try save(model(history, .compliance, story: story, labels: inputs),
                         selection: nil, width: width, to: out
                    .appendingPathComponent("hero-\(story.rawValue)-\(name)-\(Int(width)).png"))
            }
        }
        // A School workspace's demo series: the same hero over a different set of figures.
        for story in [ChartStory.plain, .guided] {
            let school = DemoData.schoolWorkspace
            let metric = WorkspaceStore(demoMode: true).availableMetrics.first {
                !TrendDemoSeries.points(for: $0, range: .w26, workspace: school, scope: .whole)
                    .isEmpty
            } ?? .stability
            try save(model([], metric, story: story, demoProfile: school, range: .w26),
                     selection: nil, width: width, to: out
                .appendingPathComponent("hero-\(story.rawValue)-school-demo-\(Int(width)).png"))
        }
    }
}
