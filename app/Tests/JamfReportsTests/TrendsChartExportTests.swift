import AppKit
import SwiftUI
import XCTest
@testable import JamfReports

/// The Trends PNG export draws the hero's definition-change rule, its line break and the
/// shading past an alert level (#526 visual pass, beta 2847).
@MainActor
final class TrendsChartExportTests: XCTestCase {
    private let day: TimeInterval = 86_400
    private lazy var points: [TrendPoint] = (0..<12).map {
        TrendPoint(date: Date(timeIntervalSince1970: 1_793_000_000 + Double($0) * day),
                   value: $0 < 6 ? 1 : 3)
    }

    private func render(
        changes: [Date], levels: [AlertLevel], labelsLineEnd: Bool = false
    ) throws -> NSBitmapImageRep {
        let view = ChartExportView(
            trendPoints: points, metric: .stale,
            domain: points.first!.date...points.last!.date, axisLabel: "Stale",
            definitionChanges: changes, alertLevels: levels, shadesAlerts: true,
            labelsLineEnd: labelsLineEnd)
            .frame(width: 848, height: 448)
            .environment(\.colorScheme, .light)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        let image = try XCTUnwrap(renderer.cgImage, "ImageRenderer returned no image")
        return NSBitmapImageRep(cgImage: image)
    }

    func testMarkerAndShadingChangeTheImage() throws {
        let plain = try render(changes: [], levels: [])
        let marked = try render(changes: [points[6].date],
                                levels: [AlertLevel(metric: .stale, threshold: 2, isBelow: false)])
        XCTAssertGreaterThan(try bytesDiffering(plain, marked), 0)
        if let dir = ProcessInfo.processInfo.environment["JRC_CHART_PREVIEW_DIR"], !dir.isEmpty {
            let url = URL(fileURLWithPath: dir).appendingPathComponent("trends-export-marked.png")
            try marked.representation(using: .png, properties: [:])?.write(to: url)
            // The same export at Guided, where the end name shares the room with the marker.
            let guided = try render(
                changes: [points[6].date],
                levels: [AlertLevel(metric: .stale, threshold: 2, isBelow: false)],
                labelsLineEnd: true)
            try guided.representation(using: .png, properties: [:])?.write(
                to: URL(fileURLWithPath: dir).appendingPathComponent("trends-export-guided.png"))
            // The whole export, as the Save image button writes it: the chart under its title,
            // range and source footer.
            let drawn = points
            let range = SummaryJSONParser.dateFormatter.string(from: drawn.first!.date)
                + " → " + SummaryJSONParser.dateFormatter.string(from: drawn.last!.date)
            let whole = DashboardChartExport.png(
                DashboardExportCanvas(
                    title: "Stale devices", subtitle: "\(range) · \(drawn.count) snapshots",
                    footnote: nil, source: FigureSource.jamfCLI) {
                        ChartExportView(
                            trendPoints: drawn, metric: .stale,
                            domain: drawn.first!.date...drawn.last!.date, axisLabel: "Stale",
                            definitionChanges: [drawn[6].date], alertLevels: [],
                            shadesAlerts: false, labelsLineEnd: true)
                    })
            try XCTUnwrap(whole).write(
                to: URL(fileURLWithPath: dir).appendingPathComponent("trends-export-whole.png"))
        }
    }

    /// How many bytes of two renders differ by more than `step` (of 255). One view does not
    /// render to the same bytes every time: the first renders in a process differ from the later
    /// ones by one level in a few thousand bytes, so a PNG compared byte for byte passed or failed
    /// by how many renders the suite had made before it. The end label is ink, far above a step.
    private func bytesDiffering(
        _ left: NSBitmapImageRep, _ right: NSBitmapImageRep, by step: Int = 8
    ) throws -> Int {
        let count = left.bytesPerRow * left.pixelsHigh
        guard left.bitsPerSample == 8, right.bitsPerSample == 8,
              left.pixelsWide == right.pixelsWide,
              count == right.bytesPerRow * right.pixelsHigh else {
            XCTFail("the two renders are not the same size at 8 bits a channel")
            return Int.max
        }
        let leftBytes = UnsafeBufferPointer(start: try XCTUnwrap(left.bitmapData), count: count)
        let rightBytes = UnsafeBufferPointer(start: try XCTUnwrap(right.bitmapData), count: count)
        return zip(leftBytes, rightBytes).reduce(0) {
            $0 + (abs(Int($1.0) - Int($1.1)) > step ? 1 : 0)
        }
    }

    /// Guided and above name the line at its end; Plain draws the export as it always did.
    func testTheEndLabelChangesTheExportOnlyWhenOn() throws {
        let plain = try render(changes: [], levels: [])
        let off = try render(changes: [], levels: [], labelsLineEnd: false)
        let on = try render(changes: [], levels: [], labelsLineEnd: true)
        XCTAssertEqual(try bytesDiffering(plain, off), 0)
        XCTAssertGreaterThan(try bytesDiffering(plain, on), 0)
    }

    /// The room the plot gives the name grows with it and stops at the cap, so a long
    /// organization-set name is cut instead of squeezing the line.
    func testEndLabelRoomGrowsWithTheNameAndStopsAtTheCap() {
        let short = TrendLineEndLabel.padding(for: "Stale")
        let long = TrendLineEndLabel.padding(for: String(repeating: "Management ", count: 12))
        XCTAssertLessThan(short, long)
        XCTAssertEqual(long, TrendLineEndLabel.maxWidth + TrendLineEndLabel.gap)
    }

    /// The exported image's title and subtitle, the takeaway's day included, are English while
    /// the screen keeps the app's language and region.
    func testExportTitlesAreEnglishWhileTheScreenStaysLocalized() {
        let french = Locale(identifier: "fr_FR")
        let english = Locale(identifier: "en_US")
        let day = points[0].date
        let dayFormat = Date.FormatStyle.dateTime.month(.abbreviated).day()
        Localization.$isPseudo.withValue(true) {
            let titles = TrendsView.exportTitles(
                points: points, label: { L("Stale") },
                takeaway: {
                    L("Stale rose since \(TrendsView.takeawaySince(day, region: french)).")
                })
            XCTAssertTrue(L("x").contains("\u{27E6}"), "the screen keeps the app's language")
            XCTAssertEqual(TrendsView.takeawaySince(day, region: french),
                           day.formatted(dayFormat.locale(french)))
            XCTAssertEqual(titles.title, "Stale")
            let subtitle = titles.subtitle ?? ""
            XCTAssertFalse(subtitle.contains("\u{27E6}"), subtitle)
            let englishDay = day.formatted(dayFormat.locale(english))
            XCTAssertTrue(subtitle.hasPrefix("Stale rose since \(englishDay). "), subtitle)
        }
    }

    /// The Export PNG's subtitle carries the hero's takeaway, which prints 2499 of 2500 as 99%.
    func testExportSubtitleTakeawayPrintsNinetyNine() {
        let shares: [MobileSummary.Share] = [
            .init(met: 2480, of: 2500), .init(met: 2450, of: 2500), .init(met: 2499, of: 2500),
        ]
        let summaries = shares.enumerated().map {
            DailySummary(
                date: TrendFixtureHistory.date($0.offset), totalDevices: 5, fileVaultPct: nil,
                compliancePct: nil, staleCount: nil, osCurrentPct: nil, crowdstrikePct: nil,
                patchPct: nil, source: "jamf-cli", protectMatched: $0.element)
        }
        let hero = TrendsHeroModel.make(
            store: TrendStore(summaries: summaries, range: .all), metric: .protectMatched,
            range: .all, story: .guided,
            labels: MetricLabelInputs(
                benchmarkLabel: nil, edrAgentName: nil, complianceIsProxy: false, staleDays: 30),
            alertLevels: [], demoProfile: nil, demoScope: .whole, percentFormat: .standard)
        let titles = TrendsView.exportTitles(
            points: hero.points, label: { hero.label }, takeaway: { hero.takeawayText })
        let subtitle = titles.subtitle ?? ""
        XCTAssertTrue(subtitle.contains("99%"), subtitle)
        XCTAssertFalse(subtitle.contains("100%"), subtitle)
    }

    /// The export label prints the newest point through the one point formatter.
    func testExportLabelUsesThePrintedValue() throws {
        let point = TrendPoint(
            date: points[0].date, value: 100, share: .init(met: 2499, of: 2500))
        XCTAssertEqual(TrendsView.pointValueText(point, format: .standard, unit: "%"), "99.9%")
    }
}
