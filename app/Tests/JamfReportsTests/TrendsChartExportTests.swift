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

    private func render(changes: [Date], levels: [AlertLevel]) throws -> NSBitmapImageRep {
        let view = ChartExportView(
            trendPoints: points, metric: .stale,
            domain: points.first!.date...points.last!.date, axisLabel: "Stale",
            definitionChanges: changes, alertLevels: levels, shadesAlerts: true)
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
        XCTAssertNotEqual(plain.representation(using: .png, properties: [:]),
                          marked.representation(using: .png, properties: [:]))
        if let dir = ProcessInfo.processInfo.environment["JRC_CHART_PREVIEW_DIR"], !dir.isEmpty {
            let url = URL(fileURLWithPath: dir).appendingPathComponent("trends-export-marked.png")
            try marked.representation(using: .png, properties: [:])?.write(to: url)
        }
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
}
